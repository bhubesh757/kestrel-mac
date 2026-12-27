import Foundation

// Safety gate, modelled on freefall's safety/gate.py (MIT): every action is allowed, confirmed
// with the user, or denied before it runs. Order: hard deny rules, always-confirm rules
// (shortcuts and typed text that can send, delete, quit or pay), then a floor on the
// accessibility name of whatever the action lands on. The gate is deterministic: no model
// call can lower a verdict.

public enum Verdict: Equatable, Sendable {
    case allow
    case confirm(String)
    case deny(String)
}

/// What the gate knows about where an action lands.
public struct GateContext: Sendable {
    public var appName: String
    public var bundleID: String?
    /// The focused element (where typing and Return go).
    public var focused: ElementInfo?
    /// The element under a click or drop, or the `#N` element.
    public var target: ElementInfo?

    public init(appName: String, bundleID: String? = nil, focused: ElementInfo? = nil, target: ElementInfo? = nil) {
        self.appName = appName
        self.bundleID = bundleID
        self.focused = focused
        self.target = target
    }
}

/// Guide: Kestrel only points, draws and talks. Act: it also operates the Mac.
public enum AgentMode: String, Sendable, CaseIterable, Equatable {
    case act, guide
}

public struct SafetyGate: Sendable {
    public var mode: AgentMode

    public init(mode: AgentMode = .act) {
        self.mode = mode
    }

    public func check(_ command: Command, _ ctx: GateContext) -> Verdict {
        if mode == .guide, command.isAction {
            return .deny("Guide mode: I can only point, draw and talk, not operate the Mac. Show the user where instead, with point, box or arrow.")
        }
        switch command {
        case .say, .ask, .note, .done, .wait, .move, .scroll, .point, .box, .arrow, .clear, .remember, .look:
            return .allow
        case .type(let text):
            return checkTyping(text, into: ctx.focused, ctx)
        case .typeElement(_, let text):
            return checkTyping(text, into: ctx.target, ctx)
        case .focusElement:
            return .allow
        case .press(let chord):
            return checkChord(chord, ctx)
        case .click(_, _, let button, _):
            // A right click only opens a menu; the menu item it picks is checked on its own.
            if button == .right { return .allow }
            return checkTarget(ctx.target)
        case .pressElement:
            return checkTarget(ctx.target)
        case .drag:
            return checkTarget(ctx.target)
        case .open(let target):
            return checkOpen(target)
        }
    }

    // MARK: Typing

    func checkTyping(_ text: String, into field: ElementInfo?, _ ctx: GateContext) -> Verdict {
        if field?.isSecure == true {
            return .deny("That's a password field. Passwords are yours to type.")
        }
        if Self.isTerminal(ctx) {
            if Self.matches(Self.dangerousShell, text) {
                return .deny("That text is a risky shell command, so I won't type it into the terminal.")
            }
            if text.contains("\n") {
                return .confirm("This runs a command in \(ctx.appName).")
            }
        }
        if Self.matches(Self.cardNumber, text) {
            return .confirm("This looks like a card number.")
        }
        if text.contains("\n") {
            return .confirm("The text has a line break, which presses Return and can send a message.")
        }
        return .allow
    }

    // MARK: Shortcuts

    static let closeCombos: Set<String> = ["cmd+q", "option+cmd+q", "cmd+w", "shift+cmd+w", "option+cmd+w",
                                           "ctrl+cmd+q", "option+cmd+escape"]
    static let deleteCombos: Set<String> = ["cmd+delete", "option+cmd+delete", "shift+cmd+delete",
                                            "option+shift+cmd+delete", "cmd+forwarddelete"]
    static let sendCombos: Set<String> = ["cmd+return", "shift+cmd+return", "option+cmd+return", "cmd+enter",
                                          "ctrl+return", "shift+cmd+d"]

    func checkChord(_ chord: KeyChord, _ ctx: GateContext) -> Verdict {
        let s = chord.description
        if Self.closeCombos.contains(s) {
            return .confirm("This closes a window or quits \(ctx.appName). Unsaved work could be lost.")
        }
        if Self.deleteCombos.contains(s) {
            return .confirm("This shortcut deletes or moves items to the Trash.")
        }
        if Self.sendCombos.contains(s) {
            return .confirm("This shortcut can send a message in \(ctx.appName).")
        }
        let plainEnter = chord.modifiers.isEmpty && (chord.key == "return" || chord.key == "enter")
        let plainSpace = chord.modifiers.isEmpty && chord.key == "space"
        if plainEnter {
            if Self.isTerminal(ctx) { return .confirm("This runs a command in \(ctx.appName).") }
            if let f = ctx.focused, let reason = Self.riskyName(f) { return .confirm(reason) }
            if Self.isMessagingApp(ctx), let f = ctx.focused, Self.isTextInput(f) {
                return .confirm("Return in \(ctx.appName) can send a message.")
            }
        }
        if plainSpace, let f = ctx.focused, !Self.isTextInput(f), let reason = Self.riskyName(f) {
            return .confirm(reason)
        }
        return .allow
    }

    // MARK: Click targets (the floor)

    func checkTarget(_ target: ElementInfo?) -> Verdict {
        guard let target, let reason = Self.riskyName(target) else { return .allow }
        return .confirm(reason)
    }

    // MARK: Opening apps and links

    static let sensitiveApps = ["system settings", "system preferences", "terminal", "keychain access",
                                "disk utility", "iterm", "migration assistant", "boot camp"]

    func checkOpen(_ target: String) -> Verdict {
        let t = target.lowercased()
        if t.hasPrefix("x-apple.systempreferences") {
            return .confirm("This opens System Settings.")
        }
        if let scheme = Self.urlScheme(target) {
            if ["http", "https", "mailto"].contains(scheme) { return .allow }
            return .confirm("This opens a \(scheme): link, which hands off to another app.")
        }
        if Self.sensitiveApps.contains(where: { t.contains($0) }) {
            return .confirm("This opens \(target), which can change your system.")
        }
        return .allow
    }

    /// The lower-cased scheme when the target is a link (RFC 3986: a letter, then letters, digits, + - .),
    /// else nil. AppOpener uses this same test, so anything opened as a link was checked as one here.
    public static func urlScheme(_ target: String) -> String? {
        let t = target.trimmingCharacters(in: .whitespaces)
        guard let colon = t.firstIndex(of: ":"), colon != t.startIndex, t.index(after: colon) != t.endIndex else { return nil }
        let scheme = t[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return scheme.lowercased()
    }

    // MARK: Helpers

    static let riskWords = try! NSRegularExpression(
        pattern: #"\b(send|send now|delete|delete account|remove|erase|trash|move to trash|empty trash|"# +
            #"pay|pay now|payment|purchase|buy|buy now|order|place order|checkout|check out|submit|post|publish|"# +
            #"transfer|sign in|log in|login|sign out|log out|unsubscribe|uninstall|format|reset|approve|"# +
            #"accept|agree|install|share|reply|reply all|forward|tweet|withdraw|don't save|discard|"# +
            #"confirm|authorize|allow|subscribe)\b"#,
        options: [.caseInsensitive])

    static let backOut: Set<String> = ["cancel", "close", "back", "not now", "no", "later", "dismiss", "go back",
                                       "keep", "don't allow", "deny", "skip"]

    static func riskyName(_ e: ElementInfo) -> String? {
        let name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if backOut.contains(name.lowercased()) { return nil }
        // Text fields are named after their content, not what they do; typing is checked separately.
        if isTextInput(e) { return nil }
        guard matches(riskWords, name) else { return nil }
        let shown = name.count > 60 ? String(name.prefix(60)) + "…" : name
        return "“\(shown)” can send, delete, pay, sign in or change settings."
    }

    static func isTextInput(_ e: ElementInfo) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"].contains(e.role)
            || e.subrole == "AXSearchField"
    }

    static let terminalBundles: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
                                               "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty",
                                               "com.github.wez.wezterm", "co.zeit.hyper"]

    static func isTerminal(_ ctx: GateContext) -> Bool {
        if let b = ctx.bundleID, terminalBundles.contains(b) { return true }
        let n = ctx.appName.lowercased()
        return ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "wezterm"].contains { n.contains($0) }
    }

    static let messagingApps = ["messages", "mail", "slack", "whatsapp", "discord", "telegram", "teams",
                                "outlook", "signal", "messenger", "skype", "zoom", "spark", "airmail"]

    static func isMessagingApp(_ ctx: GateContext) -> Bool {
        let n = ctx.appName.lowercased()
        return messagingApps.contains { n.contains($0) }
    }

    static let dangerousShell = try! NSRegularExpression(
        pattern: #"(\brm\s+-[a-z]*[rf])|(\bsudo\b)|(\bmkfs)|(\bdd\s+if=)|(\bdiskutil\s+(erase|zero|secure|partition|reformat))|"# +
            #"(:\(\)\s*\{)|((curl|wget)\b[^|\n]*\|\s*(ba|z|da)?sh\b)|(\bchmod\s+-R\s+[0-7]{3,4}\s+/)|(\bcsrutil\b)|"# +
            #"(\bshutdown\b)|(\breboot\b)|(\blaunchctl\s+(unload|remove|bootout|disable))|(>\s*/dev/(r?disk|sd))|"# +
            #"(\bkillall\b)|(\bsecurity\s+(delete|dump|find-generic-password|find-internet-password))|(\bspctl\s+--master-disable)|"# +
            #"(\bgit\s+push\s+.*--force)|(\bdefaults\s+delete\b)"#,
        options: [.caseInsensitive])

    static let cardNumber = try! NSRegularExpression(pattern: #"(?<!\d)(?:\d[ -]?){13,19}(?!\d)"#)

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
