#Requires -Version 7.2
<#
Kestrel for PowerShell 7 on macOS: a chat agent that operates your Mac with Gemini.
Same design as the Swift and Python versions (after freefall, MIT): command lines on a 0-1000 grid,
a deterministic safety gate before every action, a fresh screenshot every step.

PowerShell has no native screen, mouse or speech APIs on macOS, so this version calls built-in
macOS tools: screencapture + sips (screenshots), osascript/JXA (mouse, keys, typing, accessibility),
open (apps and links), say (spoken replies), security (Keychain).
Voice input is not available in this version: use the Swift app or Python version for that.

Importing the module only defines functions and variables; no macOS tool runs until a task starts,
so it imports (and its tests run) on Linux too.
#>

Set-StrictMode -Version Latest
$script:InputJs = Join-Path $PSScriptRoot 'mac-input.js'
$script:Service = 'app.kestrel.mac.gemini'   # same Keychain item as the Swift and Python versions
$script:Account = 'api-key'
$script:Base = 'https://generativelanguage.googleapis.com/v1beta'
# Pass native arguments verbatim (embedded quotes included) on PowerShell 7.3+; a plain variable on 7.2.
$script:PSNativeCommandArgumentPassing = 'Standard'

#region Helpers -------------------------------------------------------------------

function Get-KestrelValue($Object, [string]$Name) {
    <#
    Strict-mode-safe read of a key or property that may be missing, from a hashtable or an object.
    `return , $x` hands back $x as one object (an array stays an array, a scalar stays a scalar).
    #>
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return , $Object[$Name] }
        return $null
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -ne $p) { return , $p.Value }
    return $null
}

#endregion

#region Command grammar ---------------------------------------------------------

$script:KeyCodes = @{
    'a'=0;'s'=1;'d'=2;'f'=3;'h'=4;'g'=5;'z'=6;'x'=7;'c'=8;'v'=9;'b'=11;'q'=12;'w'=13;'e'=14;'r'=15;'y'=16;'t'=17
    '1'=18;'2'=19;'3'=20;'4'=21;'6'=22;'5'=23;'='=24;'9'=25;'7'=26;'-'=27;'8'=28;'0'=29;']'=30;'o'=31;'u'=32
    '['=33;'i'=34;'p'=35;'return'=36;'l'=37;'j'=38;"'"=39;'k'=40;';'=41;'\'=42;','=43;'/'=44;'n'=45;'m'=46
    '.'=47;'tab'=48;'space'=49;'`'=50;'delete'=51;'escape'=53;'enter'=76;'f1'=122;'f2'=120;'f3'=99;'f4'=118
    'f5'=96;'f6'=97;'f7'=98;'f8'=100;'f9'=101;'f10'=109;'f11'=103;'f12'=111;'home'=115;'pageup'=116
    'forwarddelete'=117;'end'=119;'pagedown'=121;'left'=123;'right'=124;'down'=125;'up'=126
}
# Same aliases as the Swift KeyCodes table.
$script:KeyAliases = @{
    'esc'='escape'; 'backspace'='delete'; 'del'='forwarddelete'; 'ret'='return'; 'comma'=','; 'period'='.'
    'slash'='/'; 'minus'='-'; 'equal'='='; 'equals'='='; 'semicolon'=';'; 'quote'="'"; 'backslash'='\'
    'grave'='`'; 'leftbracket'='['; 'rightbracket'=']'; 'arrowleft'='left'; 'arrowright'='right'
    'arrowup'='up'; 'arrowdown'='down'; 'page_up'='pageup'; 'page_down'='pagedown'
}
$script:ModMap = @{
    'cmd'='cmd'; 'command'='cmd'; 'meta'='cmd'; 'super'='cmd'; 'shift'='shift'; 'option'='option'; 'opt'='option'
    'alt'='option'; 'ctrl'='ctrl'; 'control'='ctrl'; 'fn'='fn'
}
$script:ModOrder = @('ctrl', 'option', 'shift', 'cmd', 'fn')
$script:ModFlags = @{ 'cmd'=0x100000; 'shift'=0x20000; 'option'=0x80000; 'ctrl'=0x40000; 'fn'=0x800000 }
$script:MaxText = 2000

function ConvertTo-KestrelTokens([string]$Line) {
    $tokens = [System.Collections.Generic.List[object]]::new()
    $i = 0
    while ($i -lt $Line.Length) {
        $c = $Line[$i]
        if ($c -eq ' ' -or $c -eq "`t") { $i++; continue }
        if ($c -eq '"' -or $c -eq [char]0x201C) {
            $curly = $c -eq [char]0x201C
            $i++; $sb = [System.Text.StringBuilder]::new(); $closed = $false
            while ($i -lt $Line.Length) {
                $d = $Line[$i]
                if ($d -eq '\' -and $i + 1 -lt $Line.Length) {
                    $e = [string]$Line[$i + 1]
                    # No `continue`/`break` inside this switch: there they would act on the switch, not the loop.
                    switch -CaseSensitive ($e) {
                        'n' { [void]$sb.Append("`n") }
                        't' { [void]$sb.Append("`t") }
                        '"' { [void]$sb.Append('"') }
                        '\' { [void]$sb.Append('\') }
                        default { [void]$sb.Append('\').Append($e) }
                    }
                    $i += 2
                    continue
                }
                if ($d -eq '"' -or ($curly -and $d -eq [char]0x201D)) { $closed = $true; $i++; break }
                [void]$sb.Append($d); $i++
            }
            if (-not $closed) { return $null }
            $tokens.Add([pscustomobject]@{ Kind = 'q'; Text = $sb.ToString() })
            continue
        }
        $j = $i
        while ($j -lt $Line.Length -and $Line[$j] -ne ' ' -and $Line[$j] -ne "`t") { $j++ }
        $tokens.Add([pscustomobject]@{ Kind = 'w'; Text = $Line.Substring($i, $j - $i) }); $i = $j
    }
    return , $tokens.ToArray()
}

function Get-KestrelInts($Tokens, [int]$Count) {
    <# Exactly $Count numbers, rounded half away from zero (like Swift's rounded()), else $null. #>
    $list = @($Tokens)
    if ($list.Count -ne $Count) { return $null }
    $out = [System.Collections.Generic.List[int]]::new()
    foreach ($t in $list) {
        $d = 0.0
        if ($t.Kind -ne 'w' -or -not [double]::TryParse($t.Text, [System.Globalization.NumberStyles]::Float,
                [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $null }
        # Refuse NaN, infinities and huge values before the [int] cast, which would throw.
        if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or [math]::Abs($d) -ge 1e9) { return $null }
        $out.Add([int][math]::Round($d, [MidpointRounding]::AwayFromZero))
    }
    return , $out.ToArray()
}

function Test-KestrelOnGrid($Values) {
    return (@($Values | Where-Object { $_ -lt 0 -or $_ -gt 1000 }).Count -eq 0)
}

function ConvertTo-KestrelChord([string]$Text) {
    $parts = @($Text.ToLowerInvariant().Split('+'))
    if ($parts -contains '') { return $null }
    $mods = @()
    if ($parts.Count -gt 1) {
        foreach ($p in $parts[0..($parts.Count - 2)]) {
            if (-not $script:ModMap.ContainsKey($p)) { return $null }
            $mods += $script:ModMap[$p]
        }
    }
    $key = $parts[-1]
    if ($script:KeyAliases.ContainsKey($key)) { $key = $script:KeyAliases[$key] }
    if (-not $script:KeyCodes.ContainsKey($key)) { return $null }
    $ordered = @($script:ModOrder | Where-Object { $mods -contains $_ })
    [pscustomobject]@{ Key = $key; Modifiers = $ordered; Text = (@($ordered) + $key) -join '+' }
}

function New-KestrelCommand([string]$Verb, $Values = @(), [string]$Text = '') {
    [pscustomobject]@{ Verb = $Verb; Args = @($Values); Text = $Text }
}

function ConvertFrom-KestrelLine {
    <# Returns a command object, $null for blank/noise lines, or a string 'invalid: reason'. #>
    param([string]$Line)
    $l = "$Line".Trim()
    if (-not $l -or $l.StartsWith('```') -or $l.StartsWith('//')) { return $null }
    # Models sometimes add list bullets; drop them.
    foreach ($bullet in '- ', '* ', '• ') {
        if ($l.StartsWith($bullet)) { $l = $l.Substring($bullet.Length).Trim() }
    }
    $tok = ConvertTo-KestrelTokens $l
    if ($null -eq $tok) { return 'invalid: unbalanced quotes' }
    if ($tok.Count -eq 0 -or $tok[0].Kind -ne 'w') { return 'invalid: a line must start with a command word' }
    $verb = $tok[0].Text.ToLowerInvariant()
    $rest = @($tok | Select-Object -Skip 1)
    $isElement = ($rest.Count -ge 1 -and $rest[0].Kind -eq 'w' -and $rest[0].Text -match '^#\d+$')
    # Every branch returns, so switch fall-through never matters.
    switch ($verb) {
        'move' {
            $p = Get-KestrelInts $rest 2
            if ($null -eq $p -or -not (Test-KestrelOnGrid $p)) { return 'invalid: move needs X Y on the 0-1000 grid' }
            return New-KestrelCommand 'move' $p
        }
        'double' {
            $p = Get-KestrelInts $rest 2
            if ($null -eq $p -or -not (Test-KestrelOnGrid $p)) { return 'invalid: double needs X Y on the 0-1000 grid' }
            return New-KestrelCommand 'click' @($p[0], $p[1], 'left', 2)
        }
        'click' {
            if ($rest.Count -lt 2) { return 'invalid: click needs X Y' }
            $p = Get-KestrelInts @($rest[0], $rest[1]) 2
            if ($null -eq $p -or -not (Test-KestrelOnGrid $p)) { return 'invalid: coordinates must be on the 0-1000 grid' }
            $button = 'left'; $count = 1
            foreach ($t in @($rest | Select-Object -Skip 2)) {
                $w = $t.Text.ToLowerInvariant()
                if ($w -in 'left', 'right', 'middle') { $button = $w }
                elseif ($w -match '^x([1-3])$') { $count = [int]$Matches[1] }
                else { return "invalid: unknown click option $w" }
            }
            return New-KestrelCommand 'click' @($p[0], $p[1], $button, $count)
        }
        'drag' {
            $p = Get-KestrelInts $rest 4
            if ($null -eq $p -or -not (Test-KestrelOnGrid $p)) { return 'invalid: drag needs X1 Y1 X2 Y2 on the 0-1000 grid' }
            return New-KestrelCommand 'drag' $p
        }
        'scroll' {
            $p = Get-KestrelInts $rest 4
            if ($null -eq $p -or -not (Test-KestrelOnGrid $p[0..1])) { return 'invalid: scroll needs X Y DX DY' }
            if ([math]::Abs($p[2]) -gt 5000 -or [math]::Abs($p[3]) -gt 5000) { return 'invalid: scroll amount too large' }
            return New-KestrelCommand 'scroll' $p
        }
        'type' {
            if ($isElement) { return 'invalid: element commands need the Swift app; click the field, then type "text"' }
            if ($rest.Count -ne 1 -or $rest[0].Kind -ne 'q') { return 'invalid: type needs "text"' }
            if ($rest[0].Text.Length -gt $script:MaxText) { return "invalid: text longer than $($script:MaxText) characters" }
            return New-KestrelCommand 'type' @() $rest[0].Text
        }
        'press' {
            if ($rest.Count -ne 1) { return 'invalid: press needs one key' }
            if ($isElement) { return 'invalid: element commands need the Swift app; use coordinates' }
            $chord = ConvertTo-KestrelChord $rest[0].Text
            if ($null -eq $chord) { return "invalid: unknown key $($rest[0].Text)" }
            return New-KestrelCommand 'press' @($chord)
        }
        'focus' { return 'invalid: element commands need the Swift app; use coordinates' }
        'open' {
            if ($rest.Count -ne 1 -or $rest[0].Kind -ne 'q') { return 'invalid: open needs "Name"' }
            $name = $rest[0].Text.Trim()
            if (-not $name -or $name.Length -gt 500) { return 'invalid: open needs a name or link' }
            return New-KestrelCommand 'open' @() $name
        }
        'wait' {
            $p = Get-KestrelInts $rest 1
            # A $null check, not truthiness: `wait 0` gives @(0), which PowerShell treats as false.
            if ($null -eq $p -or $p[0] -lt 0 -or $p[0] -gt 10000) { return 'invalid: wait needs 0-10000 ms' }
            return New-KestrelCommand 'wait' $p
        }
        { $_ -in 'say', 'ask', 'note', 'done' } {
            if ($rest.Count -eq 0 -and $verb -eq 'done') { return New-KestrelCommand 'done' @() '' }
            if ($rest.Count -ne 1 -or $rest[0].Kind -ne 'q') { return "invalid: $verb needs `"text`"" }
            if ($rest[0].Text.Length -gt $script:MaxText) { return "invalid: text longer than $($script:MaxText) characters" }
            return New-KestrelCommand $verb @() $rest[0].Text
        }
        default { return "invalid: unknown command $verb" }
    }
}

function Format-KestrelLine($Cmd) {
    <# The canonical one-line form of a command (ConvertFrom-KestrelLine reads it back to the same command). #>
    $quote = { param($s) '"' + ("$s" -replace '\\', '\\' -replace '"', '\"' -replace "`n", '\n' -replace "`t", '\t') + '"' }
    switch ($Cmd.Verb) {
        'click' {
            if ($Cmd.Args[3] -eq 2 -and $Cmd.Args[2] -eq 'left') { return "double $($Cmd.Args[0]) $($Cmd.Args[1])" }
            $s = "click $($Cmd.Args[0]) $($Cmd.Args[1])"
            if ($Cmd.Args[2] -ne 'left') { $s += " $($Cmd.Args[2])" }
            if ($Cmd.Args[3] -gt 1) { $s += " x$($Cmd.Args[3])" }
            return $s
        }
        { $_ -in 'move', 'drag', 'scroll', 'wait' } { return "$($Cmd.Verb) $($Cmd.Args -join ' ')" }
        'press' { return "press $($Cmd.Args[0].Text)" }
        default { return "$($Cmd.Verb) $(& $quote $Cmd.Text)" }
    }
}

#endregion

#region Safety gate ---------------------------------------------------------------

$script:RiskWords = '\b(send|send now|delete|delete account|remove|erase|trash|move to trash|empty trash|pay|pay now|payment|purchase|buy|buy now|order|place order|checkout|check out|submit|post|publish|transfer|sign in|log in|login|sign out|log out|unsubscribe|uninstall|format|reset|approve|accept|agree|install|share|reply|reply all|forward|tweet|withdraw|don''t save|discard|confirm|authorize|allow|subscribe)\b'
$script:BackOut = @('cancel', 'close', 'back', 'not now', 'no', 'later', 'dismiss', 'go back', 'keep', "don't allow", 'deny', 'skip')
$script:TextRoles = @('AXTextField', 'AXTextArea', 'AXComboBox', 'AXSecureTextField', 'AXSearchField')
$script:Terminals = @('terminal', 'iterm', 'warp', 'ghostty', 'kitty', 'alacritty', 'wezterm')
$script:TerminalBundles = @('com.apple.Terminal', 'com.googlecode.iterm2', 'dev.warp.Warp-Stable', 'com.mitchellh.ghostty',
    'net.kovidgoyal.kitty', 'org.alacritty', 'com.github.wez.wezterm', 'co.zeit.hyper')
$script:Messaging = @('messages', 'mail', 'slack', 'whatsapp', 'discord', 'telegram', 'teams', 'outlook', 'signal',
    'messenger', 'skype', 'zoom', 'spark', 'airmail')
$script:Sensitive = @('system settings', 'system preferences', 'terminal', 'keychain access', 'disk utility', 'iterm',
    'migration assistant', 'boot camp')
$script:Close = @('cmd+q', 'option+cmd+q', 'cmd+w', 'shift+cmd+w', 'option+cmd+w', 'ctrl+cmd+q', 'option+cmd+escape')
$script:Delete = @('cmd+delete', 'option+cmd+delete', 'shift+cmd+delete', 'option+shift+cmd+delete', 'cmd+forwarddelete')
$script:Send = @('cmd+return', 'shift+cmd+return', 'option+cmd+return', 'cmd+enter', 'ctrl+return', 'shift+cmd+d')
$script:Dangerous = '(\brm\s+-[a-z]*[rf])|(\bsudo\b)|(\bmkfs)|(\bdd\s+if=)|(\bdiskutil\s+(erase|zero|secure|partition|reformat))|(:\(\)\s*\{)|((curl|wget)\b[^|\n]*\|\s*(ba|z|da)?sh\b)|(\bchmod\s+-R\s+[0-7]{3,4}\s+/)|(\bcsrutil\b)|(\bshutdown\b)|(\breboot\b)|(\blaunchctl\s+(unload|remove|bootout|disable))|(>\s*/dev/(r?disk|sd))|(\bkillall\b)|(\bsecurity\s+(delete|dump|find-generic-password|find-internet-password))|(\bspctl\s+--master-disable)|(\bgit\s+push\s+.*--force)|(\bdefaults\s+delete\b)'
$script:Card = '(?<!\d)(?:\d[ -]?){13,19}(?!\d)'

function Test-KestrelTextInput($Element) {
    if ($null -eq $Element) { return $false }
    return ($script:TextRoles -contains "$(Get-KestrelValue $Element 'role')") -or
        ("$(Get-KestrelValue $Element 'subrole')" -eq 'AXSearchField')
}

function Test-KestrelSecure($Element) {
    if ($null -eq $Element) { return $false }
    if ((Get-KestrelValue $Element 'secure') -eq $true) { return $true }
    return ("$(Get-KestrelValue $Element 'role')" -eq 'AXSecureTextField') -or
        ("$(Get-KestrelValue $Element 'subrole')" -eq 'AXSecureTextField')
}

function Get-KestrelRiskyName($Element) {
    if ($null -eq $Element) { return $null }
    $name = "$(Get-KestrelValue $Element 'name')".Trim()
    if (-not $name -or $script:BackOut -contains $name.ToLowerInvariant()) { return $null }
    # Text fields are named after their content, not what they do; typing is checked separately.
    if (Test-KestrelTextInput $Element) { return $null }
    if ($name -notmatch $script:RiskWords) { return $null }
    if ($name.Length -gt 60) { $name = $name.Substring(0, 60) + '…' }
    return "$([char]0x201C)$name$([char]0x201D) can send, delete, pay, sign in or change settings."
}

function Test-KestrelGate {
    <#
    Returns @('allow'|'confirm'|'deny', reason).
    Context: a hashtable (or object) with AppName, optional BundleId, Focused and Target. Focused and Target
    have role and name, and optionally subrole and secure. Missing keys and properties are fine.
    #>
    param($Cmd, $Context)
    $app = "$(Get-KestrelValue $Context 'AppName')"
    $bundle = "$(Get-KestrelValue $Context 'BundleId')"
    $focused = Get-KestrelValue $Context 'Focused'
    $target = Get-KestrelValue $Context 'Target'
    $appLower = $app.ToLowerInvariant()
    $isTerminal = ($bundle -and $script:TerminalBundles -contains $bundle) -or
        (@($script:Terminals | Where-Object { $appLower.Contains($_) }).Count -gt 0)
    switch ($Cmd.Verb) {
        { $_ -in 'say', 'ask', 'note', 'done', 'wait', 'move', 'scroll' } { return @('allow', '') }
        'type' {
            $t = "$($Cmd.Text)"
            if (Test-KestrelSecure $focused) { return @('deny', "That's a password field. Passwords are yours to type.") }
            if ($isTerminal) {
                if ($t -match $script:Dangerous) { return @('deny', "That text is a risky shell command, so I won't type it into the terminal.") }
                if ($t.Contains("`n")) { return @('confirm', "This runs a command in $app.") }
            }
            if ($t -match $script:Card) { return @('confirm', 'This looks like a card number.') }
            if ($t.Contains("`n")) { return @('confirm', 'The text has a line break, which presses Return and can send a message.') }
            return @('allow', '')
        }
        'press' {
            $c = $Cmd.Args[0]
            if ($script:Close -contains $c.Text) { return @('confirm', "This closes a window or quits $app. Unsaved work could be lost.") }
            if ($script:Delete -contains $c.Text) { return @('confirm', 'This shortcut deletes or moves items to the Trash.') }
            if ($script:Send -contains $c.Text) { return @('confirm', "This shortcut can send a message in $app.") }
            $plain = @($c.Modifiers).Count -eq 0
            if ($plain -and $c.Key -in 'return', 'enter') {
                if ($isTerminal) { return @('confirm', "This runs a command in $app.") }
                $r = Get-KestrelRiskyName $focused
                if ($r) { return @('confirm', $r) }
                $isMessaging = @($script:Messaging | Where-Object { $appLower.Contains($_) }).Count -gt 0
                if ($isMessaging -and (Test-KestrelTextInput $focused)) { return @('confirm', "Return in $app can send a message.") }
            }
            if ($plain -and $c.Key -eq 'space' -and $null -ne $focused -and -not (Test-KestrelTextInput $focused)) {
                $r = Get-KestrelRiskyName $focused
                if ($r) { return @('confirm', $r) }
            }
            return @('allow', '')
        }
        'click' {
            # A right click only opens a menu; the menu item it picks is checked on its own.
            if ($Cmd.Args[2] -eq 'right') { return @('allow', '') }
            $r = Get-KestrelRiskyName $target
            if ($r) { return @('confirm', $r) }
            return @('allow', '')
        }
        'drag' {
            $r = Get-KestrelRiskyName $target
            if ($r) { return @('confirm', $r) }
            return @('allow', '')
        }
        'open' {
            $t = "$($Cmd.Text)".ToLowerInvariant()
            if ($t.StartsWith('x-apple.systempreferences')) { return @('confirm', 'This opens System Settings.') }
            if ($t -match '^([a-z][a-z0-9+.\-]*):\S') {
                $scheme = $Matches[1]
                if ($scheme -in 'http', 'https', 'mailto') { return @('allow', '') }
                return @('confirm', "This opens a $($scheme): link, which hands off to another app.")
            }
            if (@($script:Sensitive | Where-Object { $t.Contains($_) }).Count -gt 0) {
                return @('confirm', "This opens $($Cmd.Text), which can change your system.")
            }
            return @('allow', '')
        }
        default { return @('deny', "unknown action $($Cmd.Verb)") }
    }
}

#endregion

#region Prompt and Gemini --------------------------------------------------------

function Get-KestrelSystemPrompt {
    $p = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'system-prompt.txt')
    return $p.TrimEnd() + "`n- This Kestrel runs inside a terminal window. Never type into that terminal: open `"Name`" the app you need first, then act there."
}

function ConvertTo-KestrelPlain([string]$Text, [int]$Limit = 200) {
    <# A user- or screen-supplied string as one plain line that cannot pass for prompt structure. #>
    $s = ("$Text" -replace '```', ' ' -replace '"', "'" -replace '\s+', ' ').Trim()
    if ($s.Length -gt $Limit) { $s = $s.Substring(0, $Limit) + '…' }
    return $s
}

function New-KestrelContext {
    <# The per-step context block. Shot: Width, Height, AppName and Display (x, y, w, h); missing parts are fine. #>
    param([string]$Task, [int]$Turn, [int]$MaxTurns, $Shot, [string[]]$Confirmed = @(), [string[]]$Feedback = @(),
        [string[]]$Conversation = @(), [string[]]$Notes = @())
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $Conversation -and $Conversation.Count -gt 0) {
        $lines.Add('Earlier in this chat (oldest first):')
        foreach ($c in @($Conversation | Select-Object -Last 8)) { $lines.Add('- ' + (ConvertTo-KestrelPlain $c 300)) }
    }
    $lines.Add("Task: $Task")
    if ($null -ne $Notes -and $Notes.Count -gt 0) {
        $lines.Add('Notes: ' + ((@($Notes | Select-Object -Last 5) | ForEach-Object { ConvertTo-KestrelPlain $_ }) -join ' | '))
    }
    $lines.Add("Frontmost app: $(ConvertTo-KestrelPlain "$(Get-KestrelValue $Shot 'AppName')" 60)")
    $display = Get-KestrelValue $Shot 'Display'
    $w = Get-KestrelValue $Shot 'Width'
    $h = Get-KestrelValue $Shot 'Height'
    $dw = [int][double](Get-KestrelValue $display 'w')
    $dh = [int][double](Get-KestrelValue $display 'h')
    $lines.Add("Screenshot: ${w}x${h} px of a ${dw}x${dh} pt display; write every X Y on the 0-1000 grid")
    $done = if ($null -ne $Confirmed -and $Confirmed.Count -gt 0) { @($Confirmed | Select-Object -Last 12) -join '; ' } else { 'nothing' }
    $lines.Add("Done so far: $done")
    if ($null -ne $Feedback -and $Feedback.Count -gt 0) { $lines.Add('Feedback: ' + (@($Feedback | Select-Object -Last 6) -join ' | ')) }
    $lines.Add("Step $Turn of $MaxTurns. Reply with command lines only.")
    return ($lines -join "`n")
}

function Get-KestrelKey {
    if ($env:GEMINI_API_KEY) { return $env:GEMINI_API_KEY }
    $k = & security find-generic-password -s $script:Service -a $script:Account -w 2>$null
    if ($LASTEXITCODE -eq 0 -and $k) { return "$k".Trim() }
    return $null
}

function Set-KestrelKey {
    <# Saves the key in the login Keychain. `security` prompts for it, so it never appears in a command line. #>
    & security add-generic-password -U -s $script:Service -a $script:Account -w
}

function Protect-KestrelText([string]$Text, [string]$Key) {
    <# Removes the key (and anything shaped like a Google API key) before text is shown or logged. #>
    if ($Key -and $Key.Length -ge 8) { $Text = $Text.Replace($Key, '[redacted]') }
    return $Text -replace 'AIza[0-9A-Za-z_\-]{20,}', '[redacted]'
}

function Invoke-KestrelGemini {
    param([string]$Key, [string]$Model, [string]$System, [object[]]$Turns)
    if ($Model -notmatch '^[A-Za-z0-9._-]{1,100}$') { throw 'The Gemini model name is not valid.' }
    $contents = foreach ($t in $Turns) {
        $parts = @(@{ text = "$(Get-KestrelValue $t 'text')" })
        $jpeg = Get-KestrelValue $t 'jpeg'
        if ($null -ne $jpeg -and @($jpeg).Count -gt 0) {
            $parts += @{ inlineData = @{ mimeType = 'image/jpeg'; data = [Convert]::ToBase64String([byte[]]$jpeg) } }
        }
        @{ role = "$(Get-KestrelValue $t 'role')"; parts = $parts }
    }
    $body = @{
        systemInstruction = @{ parts = @(@{ text = $System }) }
        contents          = @($contents)
        generationConfig  = @{ temperature = 0.2; maxOutputTokens = 8192 }
    } | ConvertTo-Json -Depth 8 -Compress
    try {
        $r = Invoke-RestMethod -Method Post -Uri "$script:Base/models/$($Model):generateContent" -Body $body `
            -ContentType 'application/json' -Headers @{ 'x-goog-api-key' = $Key } -TimeoutSec 90
    } catch {
        $detail = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { $_.Exception.Message }
        throw (Protect-KestrelText "Gemini request failed: $detail" $Key)
    }
    $block = Get-KestrelValue (Get-KestrelValue $r 'promptFeedback') 'blockReason'
    if ($block) { throw "Gemini blocked the request ($block)." }
    $candidates = Get-KestrelValue $r 'candidates'
    if ($null -eq $candidates -or @($candidates).Count -eq 0) { throw 'Gemini returned no answer.' }
    $first = @($candidates)[0]
    $finish = "$(Get-KestrelValue $first 'finishReason')"
    if ($finish -in 'SAFETY', 'BLOCKLIST', 'PROHIBITED_CONTENT', 'SPII') { throw "Gemini blocked the request ($finish)." }
    $parts = Get-KestrelValue (Get-KestrelValue $first 'content') 'parts'
    $texts = foreach ($p in $parts) {
        if ($null -ne $p -and (Get-KestrelValue $p 'thought') -ne $true) { "$(Get-KestrelValue $p 'text')" }
    }
    return (@($texts) -join '')
}

#endregion

#region Mac layer ----------------------------------------------------------------

function Invoke-KestrelJs { param([string[]]$Arguments) (& osascript -l JavaScript $script:InputJs @Arguments 2>$null) }

function Get-KestrelFrontApp {
    $name = & osascript -e 'tell application "System Events" to get name of first application process whose frontmost is true' 2>$null
    return "$name".Trim()
}

function Get-KestrelScreenshot {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("kestrel-{0}.jpg" -f [guid]::NewGuid())
    try {
        & screencapture -x -m -C -t jpg $tmp
        if (-not (Test-Path -LiteralPath $tmp)) { throw 'screencapture failed. Allow Screen Recording for your terminal app.' }
        & sips -Z 1366 -s formatOptions 65 $tmp *> $null
        $info = (& sips -g pixelWidth -g pixelHeight $tmp) -join ' '
        $w = [int]([regex]::Match($info, 'pixelWidth: (\d+)').Groups[1].Value)
        $h = [int]([regex]::Match($info, 'pixelHeight: (\d+)').Groups[1].Value)
        $bounds = Invoke-KestrelJs @('bounds') | ConvertFrom-Json
        [pscustomobject]@{ Jpeg = [System.IO.File]::ReadAllBytes($tmp); Width = $w; Height = $h; Display = $bounds; AppName = (Get-KestrelFrontApp) }
    } finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
}

function ConvertTo-KestrelScreen($Shot, [int]$X, [int]$Y) {
    $d = Get-KestrelValue $Shot 'Display'
    $x0 = [double](Get-KestrelValue $d 'x'); $y0 = [double](Get-KestrelValue $d 'y')
    $dw = [double](Get-KestrelValue $d 'w'); $dh = [double](Get-KestrelValue $d 'h')
    return @(($x0 + $X / 1000.0 * $dw), ($y0 + $Y / 1000.0 * $dh))
}

function Get-KestrelGateContext($Cmd, $Shot) {
    $ctx = @{ AppName = (Get-KestrelFrontApp); Focused = $null; Target = $null }
    $f = Invoke-KestrelJs @('focused')
    if ($f -and $f -ne 'null') { $ctx.Focused = $f | ConvertFrom-Json }
    $pt = $null
    if ($Cmd.Verb -eq 'click') { $pt = @($Cmd.Args[0], $Cmd.Args[1]) }
    elseif ($Cmd.Verb -eq 'drag') { $pt = @($Cmd.Args[2], $Cmd.Args[3]) }
    if ($null -ne $pt) {
        $s = ConvertTo-KestrelScreen $Shot $pt[0] $pt[1]
        $t = Invoke-KestrelJs @('element', "$($s[0])", "$($s[1])")
        if ($t -and $t -ne 'null') { $ctx.Target = $t | ConvertFrom-Json }
    }
    return $ctx
}

function Invoke-KestrelAction($Cmd, $Shot) {
    switch ($Cmd.Verb) {
        'open' {
            $t = $Cmd.Text
            $folders = @{ downloads = '~/Downloads'; documents = '~/Documents'; desktop = '~/Desktop'; applications = '/Applications'; home = '~' }
            if ($t -match '^[a-zA-Z][a-zA-Z0-9+.\-]*:.+') { & open $t }
            elseif ($folders.ContainsKey($t.ToLowerInvariant())) { & open ($folders[$t.ToLowerInvariant()] -replace '^~', $HOME) }
            else { & open -a $t; if ($LASTEXITCODE -ne 0) { throw "Couldn't find the app $t" } }
            Start-Sleep -Milliseconds 600
        }
        'move' { $s = ConvertTo-KestrelScreen $Shot $Cmd.Args[0] $Cmd.Args[1]; $null = Invoke-KestrelJs @('move', "$($s[0])", "$($s[1])") }
        'click' { $s = ConvertTo-KestrelScreen $Shot $Cmd.Args[0] $Cmd.Args[1]; $null = Invoke-KestrelJs @('click', "$($s[0])", "$($s[1])", "$($Cmd.Args[2])", "$($Cmd.Args[3])") }
        'drag' {
            $a = ConvertTo-KestrelScreen $Shot $Cmd.Args[0] $Cmd.Args[1]; $b = ConvertTo-KestrelScreen $Shot $Cmd.Args[2] $Cmd.Args[3]
            $null = Invoke-KestrelJs @('drag', "$($a[0])", "$($a[1])", "$($b[0])", "$($b[1])")
        }
        'scroll' { $s = ConvertTo-KestrelScreen $Shot $Cmd.Args[0] $Cmd.Args[1]; $null = Invoke-KestrelJs @('scroll', "$($s[0])", "$($s[1])", "$($Cmd.Args[2])", "$($Cmd.Args[3])") }
        'press' {
            $c = $Cmd.Args[0]; $flags = 0
            foreach ($m in @($c.Modifiers)) { $flags = $flags -bor $script:ModFlags[$m] }
            $null = Invoke-KestrelJs @('key', "$($script:KeyCodes[$c.Key])", "$flags")
        }
        'type' {
            # Text goes in as an argument after the script file (never spliced into script source), line by line;
            # each line break is pressed as Return.
            $lines = @("$($Cmd.Text)" -split "`n")
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i]) { $null = Invoke-KestrelJs @('type', $lines[$i]) }
                if ($i -lt $lines.Count - 1) { $null = Invoke-KestrelJs @('key', '36', '0') }
            }
        }
    }
}

#endregion

#region Agent loop and chat ------------------------------------------------------

function Invoke-KestrelTask {
    <#
    Runs one task and returns @{ Kind = done|asked|stopped|failed|out_of_steps; Text }.
    Injectable (the tests use fakes): -Planner { param($system, $turns) reply text }, -Snapshot { shot },
    -GateContext { param($cmd, $shot) context }, -Perform { param($cmd, $shot) }, -Confirm { param($action, $reason) $true to allow },
    -OnEvent { param($kind, $text) }. Output of the action and event blocks is discarded, so it never leaks into the result.
    #>
    param([string]$Task, [string]$Key, [string]$Model = 'gemini-3-flash-preview', [int]$MaxTurns = 25, [int]$MaxActions = 8,
        [string[]]$Conversation = @(), [scriptblock]$Planner, [scriptblock]$Confirm, [scriptblock]$Snapshot,
        [scriptblock]$GateContext, [scriptblock]$Perform, [scriptblock]$OnEvent = { param($k, $t) },
        [int]$SettleMs = 700, [int]$RetryDelayMs = 1000)
    $MaxTurns = [math]::Max(1, [math]::Min($MaxTurns, 200))
    $MaxActions = [math]::Max(1, $MaxActions)
    if ($null -eq $Conversation) { $Conversation = @() }
    if (-not $Planner) { $Planner = { param($sys, $turns) Invoke-KestrelGemini -Key $Key -Model $Model -System $sys -Turns $turns } }
    if (-not $Snapshot) { $Snapshot = { Get-KestrelScreenshot } }
    if (-not $GateContext) { $GateContext = { param($c, $s) Get-KestrelGateContext $c $s } }
    if (-not $Perform) { $Perform = { param($c, $s) Invoke-KestrelAction $c $s } }
    if (-not $Confirm) {
        $Confirm = {
            param($action, $reason)
            Write-Host "`n  Allow this step? $action`n  $reason" -ForegroundColor Yellow
            (Read-Host "  Type 'yes' to allow once") -match '^(y|yes)$'
        }
    }
    $system = Get-KestrelSystemPrompt
    $history = @(); $confirmed = @(); $notes = @(); $feedback = @(); $empty = 0
    for ($turn = 1; $turn -le $MaxTurns; $turn++) {
        $null = & $OnEvent 'status' "Looking at the screen · step $turn of $MaxTurns"
        try { $shot = & $Snapshot }
        catch { return @{ Kind = 'failed'; Text = "I couldn't read the screen: $($_.Exception.Message)" } }
        $context = New-KestrelContext -Task $Task -Turn $turn -MaxTurns $MaxTurns -Shot $shot -Confirmed $confirmed `
            -Feedback $feedback -Notes $notes -Conversation $Conversation
        $feedback = @()   # feedback reaches exactly one step: the one after it was written
        $turns = @($history | Select-Object -Last 6) + @(@{ role = 'user'; text = $context; jpeg = (Get-KestrelValue $shot 'Jpeg') })

        $null = & $OnEvent 'status' "Thinking · step $turn"
        # The whole reply arrives before any line runs, so the one retry can never repeat an action.
        $reply = ''
        for ($attempt = 1; $attempt -le 2; $attempt++) {
            try {
                $reply = @(& $Planner $system $turns | ForEach-Object { "$_" }) -join "`n"
                break
            } catch {
                if ($attempt -ge 2) { return @{ Kind = 'failed'; Text = (Protect-KestrelText "$($_.Exception.Message)" $Key) } }
                $null = & $OnEvent 'notice' 'The model connection dropped; trying once more.'
                if ($RetryDelayMs -gt 0) { Start-Sleep -Milliseconds $RetryDelayMs }
            }
        }
        $history += @(@{ role = 'user'; text = $context }, @{ role = 'model'; text = $(if ($reply) { $reply } else { '(no reply)' }) })

        $actions = 0; $commands = 0
        # Plain `if`s, not `switch`: inside a switch, `continue` and `break` act on the switch instead of this loop.
        foreach ($line in ($reply -split "`r?`n")) {
            $cmd = ConvertFrom-KestrelLine $line
            if ($null -eq $cmd) { continue }
            if ($cmd -is [string]) { $feedback += "Ignored `"$(ConvertTo-KestrelPlain $line 80)`": $($cmd.Substring(9))"; continue }
            $commands++
            $verb = $cmd.Verb
            if ($verb -eq 'say') { $null = & $OnEvent 'say' $cmd.Text; continue }
            if ($verb -eq 'note') { $notes += $cmd.Text; continue }
            if ($verb -eq 'done') { return @{ Kind = 'done'; Text = $cmd.Text } }
            if ($verb -eq 'ask') { return @{ Kind = 'asked'; Text = $cmd.Text } }
            if ($verb -eq 'wait') { Start-Sleep -Milliseconds $cmd.Args[0]; continue }

            if ($actions -ge $MaxActions) { $feedback += "Only $MaxActions actions run per step; check the new screenshot."; break }
            $lineText = Format-KestrelLine $cmd
            $ctx = & $GateContext $cmd $shot
            $verdict = @(Test-KestrelGate $cmd $ctx)
            if ($verdict[0] -eq 'deny') {
                $feedback += "Refused $($lineText): $($verdict[1])"
                $null = & $OnEvent 'notice' "Blocked: $($verdict[1])"
                break
            }
            if ($verdict[0] -eq 'confirm') {
                $null = & $OnEvent 'status' 'Waiting for your OK'
                $ok = [bool](& $Confirm $lineText $verdict[1] | Select-Object -Last 1)
                if (-not $ok) { return @{ Kind = 'stopped'; Text = "You said no to: $lineText." } }
            }
            try { $null = & $Perform $cmd $shot }
            catch { $feedback += "$lineText failed: $($_.Exception.Message)"; break }
            $actions++
            $confirmed += $lineText
            $null = & $OnEvent 'action' $lineText
            if ($verb -eq 'open') { break }
        }
        if ($commands -eq 0) {
            $empty++
            if ($empty -ge 3) { return @{ Kind = 'failed'; Text = 'The model kept replying without usable commands.' } }
            $feedback += 'Your last reply had no usable commands. Reply with command lines only, from the list.'
        } else { $empty = 0 }
        if ($actions -gt 0 -and $SettleMs -gt 0) { Start-Sleep -Milliseconds $SettleMs }
    }
    return @{ Kind = 'out_of_steps'; Text = "$MaxTurns" }
}

function Start-Kestrel {
    <#
    .SYNOPSIS
    Chat with Kestrel in the terminal. Type a task or a question. Commands: /key /model NAME /speak /quit.
    Ctrl-C stops a running task at once and leaves the chat; run Start-Kestrel again to go on.
    #>
    param([string]$Model = 'gemini-3-flash-preview', [int]$MaxSteps = 25, [switch]$Speak)
    $conversation = @()
    $speakOn = [bool]$Speak
    Write-Host 'Kestrel (PowerShell) · type a task or question · /key /model NAME /speak /quit · Ctrl-C stops a task' -ForegroundColor Cyan
    if (-not (Get-KestrelKey)) { Write-Host 'No Gemini key yet. Type /key to save one in your Keychain (or set $env:GEMINI_API_KEY).' -ForegroundColor Yellow }
    if ((Invoke-KestrelJs @('trusted')) -ne 'true') { Write-Host 'Allow Accessibility for your terminal app in System Settings › Privacy & Security.' -ForegroundColor Yellow }
    while ($true) {
        $line = "$(Read-Host "`nYou")".Trim()
        if (-not $line) { continue }
        # Plain `if`s: a `continue` inside `switch` would not reach this loop.
        if ($line -match '^/(quit|exit)$') { return }
        if ($line -eq '/key') { Set-KestrelKey; continue }
        if ($line -match '^/model\s+(\S+)$') { $Model = $Matches[1]; Write-Host "Model: $Model"; continue }
        if ($line -eq '/speak') { $speakOn = -not $speakOn; Write-Host "Spoken replies $(if ($speakOn) { 'on' } else { 'off' })"; continue }
        if ($line.StartsWith('/')) { Write-Host 'Commands: /key /model NAME /speak /quit' -ForegroundColor DarkGray; continue }
        $key = Get-KestrelKey
        if (-not $key) { Write-Host 'Add your Gemini key first: /key' -ForegroundColor Yellow; continue }
        $speakNow = $speakOn
        # GetNewClosure keeps $speakNow; the block only uses built-in commands, which a closure can always reach.
        $onEvent = {
            param($kind, $text)
            if ($kind -eq 'say') {
                Write-Host "Kestrel: $text" -ForegroundColor Cyan
                if ($speakNow -and $text) {
                    $psi = [System.Diagnostics.ProcessStartInfo]::new('say')
                    $psi.ArgumentList.Add(" $text")   # the leading space keeps text that starts with '-' from reading as an option
                    $null = [System.Diagnostics.Process]::Start($psi)
                }
            } elseif ($kind -eq 'status') {
                Write-Host "  … $text" -ForegroundColor DarkGray
            } else {
                Write-Host "  · $text" -ForegroundColor DarkYellow
            }
        }.GetNewClosure()
        $out = Invoke-KestrelTask -Task $line -Key $key -Model $Model -MaxTurns $MaxSteps -Conversation $conversation -OnEvent $onEvent
        $conversation = @(@($conversation) + "User: $line" + "Kestrel ($($out.Kind)): $($out.Text)" | Select-Object -Last 16)
        $color = if ($out.Kind -eq 'failed') { 'Red' } elseif ($out.Kind -in 'done', 'asked') { 'Cyan' } else { 'Yellow' }
        $msg = if ($out.Kind -eq 'out_of_steps') { "I stopped after $($out.Text) steps without finishing." } else { $out.Text }
        if ($msg) { Write-Host "Kestrel: $msg" -ForegroundColor $color }
        if ($speakOn -and $out.Kind -eq 'asked' -and $out.Text) {
            $psi = [System.Diagnostics.ProcessStartInfo]::new('say')
            $psi.ArgumentList.Add(" $($out.Text)")
            $null = [System.Diagnostics.Process]::Start($psi)
        }
    }
}

#endregion

Export-ModuleMember -Function ConvertFrom-KestrelLine, Format-KestrelLine, Test-KestrelGate, New-KestrelContext, `
    Invoke-KestrelTask, Start-Kestrel, Set-KestrelKey, Get-KestrelKey, Protect-KestrelText
