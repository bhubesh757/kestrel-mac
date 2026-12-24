import Foundation

// Command grammar adapted from freefall's planner protocol (MIT, github.com/walidboulanouar/freefall):
// the model writes one command per line and each complete line runs as soon as it arrives.
// Coordinates are on a 0-1000 grid over the screenshot, which suits Gemini's spatial output.

public enum MouseButton: String, Sendable, Equatable, CaseIterable {
    case left, right, middle
}

public enum Modifier: String, Sendable, Hashable, CaseIterable {
    case cmd, shift, option, ctrl, fn

    static func from(_ word: String) -> Modifier? {
        switch word {
        case "cmd", "command", "meta", "super": return .cmd
        case "shift": return .shift
        case "option", "opt", "alt": return .option
        case "ctrl", "control": return .ctrl
        case "fn": return .fn
        default: return nil
        }
    }

    /// Order used when printing a chord, so `cmd+shift+t` always reads the same.
    static let printOrder: [Modifier] = [.ctrl, .option, .shift, .cmd, .fn]
}

public struct KeyChord: Equatable, Sendable, CustomStringConvertible {
    public var modifiers: Set<Modifier>
    public var key: String

    public init(modifiers: Set<Modifier> = [], key: String) {
        self.modifiers = modifiers
        self.key = key
    }

    public var description: String {
        let mods = Modifier.printOrder.filter { modifiers.contains($0) }.map(\.rawValue)
        return (mods + [key]).joined(separator: "+")
    }

    /// Parses `cmd+shift+t`, `return`, `option+left`. The key must be a known key name.
    public static func parse(_ text: String) -> KeyChord? {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty }) else { return nil }
        var mods = Set<Modifier>()
        for part in parts.dropLast() {
            guard let m = Modifier.from(part) else { return nil }
            mods.insert(m)
        }
        guard let key = KeyCodes.canonicalName(parts[parts.count - 1]) else { return nil }
        return KeyChord(modifiers: mods, key: key)
    }
}

public enum Command: Equatable, Sendable {
    case move(x: Int, y: Int)
    case click(x: Int, y: Int, button: MouseButton, count: Int)
    case drag(x1: Int, y1: Int, x2: Int, y2: Int)
    case scroll(x: Int, y: Int, dx: Int, dy: Int)
    case type(String)
    case press(KeyChord)
    case pressElement(Int)
    case typeElement(Int, String)
    case focusElement(Int)
    case open(String)
    case wait(ms: Int)
    case say(String)
    case ask(String)
    case note(String)
    case done(String)
    // Guidance: drawn on the Kestrel overlay, never touches the Mac. Coordinates on the 0-1000 grid.
    case point(x: Int, y: Int, label: String)
    case box(x1: Int, y1: Int, x2: Int, y2: Int, label: String)
    case arrow(x1: Int, y1: Int, x2: Int, y2: Int, label: String)
    case clear
    /// A fact the user's memory keeps across tasks.
    case remember(String)
    /// Ask for a fresh screenshot on the next step (the accessibility list wasn't enough).
    case look

    /// Commands that act on the Mac (and so pass the safety gate).
    public var isAction: Bool {
        switch self {
        case .say, .ask, .note, .done, .wait, .point, .box, .arrow, .clear, .remember, .look: return false
        default: return true
        }
    }

    /// Non-mutating on-screen guidance (drawn by the overlay).
    public var isGuidance: Bool {
        switch self {
        case .point, .box, .arrow, .clear: return true
        default: return false
        }
    }

    public var elementID: Int? {
        switch self {
        case .pressElement(let id), .typeElement(let id, _), .focusElement(let id): return id
        default: return nil
        }
    }

    /// The point (grid units) the command lands on, used to look up what is under it.
    public var targetPoint: (x: Int, y: Int)? {
        switch self {
        case .click(let x, let y, _, _): return (x, y)
        case .drag(_, _, let x2, let y2): return (x2, y2)
        default: return nil
        }
    }

    /// Canonical one-line form, as fed back to the model under "Done so far".
    public var line: String {
        switch self {
        case .move(let x, let y): return "move \(x) \(y)"
        case .click(let x, let y, let b, let n):
            var s = n == 2 && b == .left ? "double \(x) \(y)" : "click \(x) \(y)"
            if !(n == 2 && b == .left) {
                if b != .left { s += " \(b.rawValue)" }
                if n > 1 { s += " x\(n)" }
            }
            return s
        case .drag(let a, let b, let c, let d): return "drag \(a) \(b) \(c) \(d)"
        case .scroll(let x, let y, let dx, let dy): return "scroll \(x) \(y) \(dx) \(dy)"
        case .type(let t): return "type \(Quote.encode(t))"
        case .press(let chord): return "press \(chord)"
        case .pressElement(let id): return "press #\(id)"
        case .typeElement(let id, let t): return "type #\(id) \(Quote.encode(t))"
        case .focusElement(let id): return "focus #\(id)"
        case .open(let t): return "open \(Quote.encode(t))"
        case .wait(let ms): return "wait \(ms)"
        case .say(let t): return "say \(Quote.encode(t))"
        case .ask(let t): return "ask \(Quote.encode(t))"
        case .note(let t): return "note \(Quote.encode(t))"
        case .done(let t): return "done \(Quote.encode(t))"
        case .point(let x, let y, let l): return "point \(x) \(y)" + Self.labelSuffix(l)
        case .box(let a, let b, let c, let d, let l): return "box \(a) \(b) \(c) \(d)" + Self.labelSuffix(l)
        case .arrow(let a, let b, let c, let d, let l): return "arrow \(a) \(b) \(c) \(d)" + Self.labelSuffix(l)
        case .clear: return "clear"
        case .remember(let t): return "remember \(Quote.encode(t))"
        case .look: return "look"
        }
    }

    private static func labelSuffix(_ l: String) -> String {
        l.isEmpty ? "" : " " + Quote.encode(l)
    }
}

enum Quote {
    static func encode(_ s: String) -> String {
        var out = "\""
        for ch in s {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n", "\r\n": out += "\\n"  // "\r\n" is a single Character in Swift
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out + "\""
    }
}

public enum ParseResult: Equatable, Sendable {
    case command(Command)
    case skip
    case invalid(String)
}

/// Carries a failed ParseResult through Result (ParseResult itself is not an Error).
struct ParseError: Error {
    let result: ParseResult
    init(_ r: ParseResult) { result = r }
}

public enum CommandParser {
    public static let gridMax = 1000
    public static let maxTextLength = 2000
    public static let maxMemoryLength = 300
    public static let maxLabelLength = 80

    enum Token: Equatable {
        case word(String)
        case quoted(String)

        var text: String {
            switch self {
            case .word(let s), .quoted(let s): return s
            }
        }
    }

    public static func parse(_ raw: String) -> ParseResult {
        var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("```") || line.hasPrefix("//") { return .skip }
        // Models sometimes add list bullets; drop them.
        for bullet in ["- ", "* ", "• "] where line.hasPrefix(bullet) {
            line = String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
        }
        guard let tokens = tokenize(line) else { return .invalid("unbalanced quotes") }
        guard case .word(let first)? = tokens.first else { return .invalid("a line must start with a command word") }
        let verb = first.lowercased()
        let args = Array(tokens.dropFirst())

        switch verb {
        case "move":
            guard let p = ints(args, 2) else { return .invalid("move needs X Y") }
            return grid(p) ?? .command(.move(x: p[0], y: p[1]))
        case "click":
            guard args.count >= 2, let p = ints(Array(args.prefix(2)), 2) else { return .invalid("click needs X Y") }
            if let bad = grid(p) { return bad }
            var button = MouseButton.left
            var count = 1
            for extra in args.dropFirst(2) {
                let w = extra.text.lowercased()
                if let b = MouseButton(rawValue: w) {
                    button = b
                } else if w.hasPrefix("x"), let n = Int(w.dropFirst()), (1...3).contains(n) {
                    count = n
                } else {
                    return .invalid("unknown click option \(w)")
                }
            }
            return .command(.click(x: p[0], y: p[1], button: button, count: count))
        case "double":
            guard let p = ints(args, 2) else { return .invalid("double needs X Y") }
            return grid(p) ?? .command(.click(x: p[0], y: p[1], button: .left, count: 2))
        case "drag":
            guard let p = ints(args, 4) else { return .invalid("drag needs X1 Y1 X2 Y2") }
            return grid(p) ?? .command(.drag(x1: p[0], y1: p[1], x2: p[2], y2: p[3]))
        case "scroll":
            guard let p = ints(args, 4) else { return .invalid("scroll needs X Y DX DY") }
            if let bad = grid(Array(p.prefix(2))) { return bad }
            guard abs(p[2]) <= 5000, abs(p[3]) <= 5000 else { return .invalid("scroll amount too large") }
            return .command(.scroll(x: p[0], y: p[1], dx: p[2], dy: p[3]))
        case "type":
            if args.count == 2, let id = elementID(args[0]), case .quoted(let t) = args[1] {
                return text(t) ?? .command(.typeElement(id, t))
            }
            guard args.count == 1, case .quoted(let t) = args[0] else { return .invalid("type needs \"text\"") }
            return text(t) ?? .command(.type(t))
        case "press":
            guard args.count == 1 else { return .invalid("press needs one key or #N") }
            if let id = elementID(args[0]) { return .command(.pressElement(id)) }
            guard let chord = KeyChord.parse(args[0].text) else { return .invalid("unknown key \(args[0].text)") }
            return .command(.press(chord))
        case "focus":
            guard args.count == 1, let id = elementID(args[0]) else { return .invalid("focus needs #N") }
            return .command(.focusElement(id))
        case "open":
            guard args.count == 1, case .quoted(let t) = args[0] else { return .invalid("open needs \"Name\"") }
            let trimmed = t.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.count <= 500 else { return .invalid("open needs a name or link") }
            return .command(.open(trimmed))
        case "wait":
            guard let p = ints(args, 1), (0...10_000).contains(p[0]) else { return .invalid("wait needs 0-10000 ms") }
            return .command(.wait(ms: p[0]))
        case "point":
            guard args.count >= 2, let p = ints(Array(args.prefix(2)), 2) else { return .invalid("point needs X Y \"label\"") }
            if let bad = grid(p) { return bad }
            switch label(Array(args.dropFirst(2))) {
            case .failure(let e): return e.result
            case .success(let l): return .command(.point(x: p[0], y: p[1], label: l))
            }
        case "box", "arrow":
            guard args.count >= 4, let p = ints(Array(args.prefix(4)), 4) else { return .invalid("\(verb) needs X1 Y1 X2 Y2 \"label\"") }
            if let bad = grid(p) { return bad }
            switch label(Array(args.dropFirst(4))) {
            case .failure(let e): return e.result
            case .success(let l):
                return .command(verb == "box" ? .box(x1: p[0], y1: p[1], x2: p[2], y2: p[3], label: l)
                                : .arrow(x1: p[0], y1: p[1], x2: p[2], y2: p[3], label: l))
            }
        case "clear":
            guard args.isEmpty else { return .invalid("clear takes no arguments") }
            return .command(.clear)
        case "look":
            guard args.isEmpty else { return .invalid("look takes no arguments") }
            return .command(.look)
        case "remember":
            guard args.count == 1, case .quoted(let t) = args[0] else { return .invalid("remember needs \"text\"") }
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maxMemoryLength else { return .invalid("remember needs short text") }
            return .command(.remember(trimmed))
        case "say", "ask", "note", "done":
            let t: String
            if args.isEmpty, verb == "done" {
                t = ""
            } else {
                guard args.count == 1, case .quoted(let q) = args[0] else { return .invalid("\(verb) needs \"text\"") }
                t = q
            }
            if let bad = text(t) { return bad }
            switch verb {
            case "say": return .command(.say(t))
            case "ask": return .command(.ask(t))
            case "note": return .command(.note(t))
            default: return .command(.done(t))
            }
        default:
            return .invalid("unknown command \(verb)")
        }
    }

    static func tokenize(_ line: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == " " || c == "\t" { i += 1; continue }
            if c == "\"" || c == "\u{201C}" {
                let curly = c == "\u{201C}"
                var s = ""
                i += 1
                var closed = false
                while i < chars.count {
                    let d = chars[i]
                    if d == "\\", i + 1 < chars.count {
                        let e = chars[i + 1]
                        switch e {
                        case "n": s.append("\n")
                        case "t": s.append("\t")
                        case "\"": s.append("\"")
                        case "\\": s.append("\\")
                        default: s.append("\\"); s.append(e)
                        }
                        i += 2
                        continue
                    }
                    // A straight quote closes only on a straight quote, so curly quotes can sit inside text.
                    if d == "\"" || (curly && d == "\u{201D}") { closed = true; i += 1; break }
                    s.append(d)
                    i += 1
                }
                guard closed else { return nil }
                tokens.append(.quoted(s))
                continue
            }
            var w = ""
            while i < chars.count, chars[i] != " ", chars[i] != "\t" {
                w.append(chars[i])
                i += 1
            }
            tokens.append(.word(w))
        }
        return tokens
    }

    static func ints(_ args: [Token], _ n: Int) -> [Int]? {
        guard args.count == n else { return nil }
        var out: [Int] = []
        for a in args {
            // Bound the value before Int(_:) so a huge number is refused instead of trapping.
            guard case .word(let w) = a, let d = Double(w), d.isFinite, abs(d) < 1_000_000_000 else { return nil }
            out.append(Int(d.rounded()))
        }
        return out
    }

    static func grid(_ values: [Int]) -> ParseResult? {
        values.allSatisfy { (0...gridMax).contains($0) } ? nil : .invalid("coordinates must be on the 0-1000 grid")
    }

    /// An optional quoted label after the coordinates.
    static func label(_ rest: [Token]) -> Swift.Result<String, ParseError> {
        if rest.isEmpty { return .success("") }
        guard rest.count == 1, case .quoted(let q) = rest[0] else { return .failure(ParseError(.invalid("label must be one \"quoted\" string"))) }
        let l = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard l.count <= maxLabelLength else { return .failure(ParseError(.invalid("label longer than \(maxLabelLength) characters"))) }
        return .success(l)
    }

    static func text(_ t: String) -> ParseResult? {
        t.count <= maxTextLength ? nil : .invalid("text longer than \(maxTextLength) characters")
    }

    static func elementID(_ token: Token) -> Int? {
        guard case .word(let w) = token, w.hasPrefix("#"), let n = Int(w.dropFirst()), n >= 0 else { return nil }
        return n
    }
}

/// macOS virtual key codes (ANSI layout). Pure data so the parser can validate key names off-Mac.
public enum KeyCodes {
    public static let table: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "escape": 53, "enter": 76,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    static let aliases: [String: String] = [
        "esc": "escape", "backspace": "delete", "del": "forwarddelete", "ret": "return",
        "comma": ",", "period": ".", "slash": "/", "minus": "-", "equal": "=", "equals": "=",
        "semicolon": ";", "quote": "'", "backslash": "\\", "grave": "`",
        "leftbracket": "[", "rightbracket": "]", "arrowleft": "left", "arrowright": "right",
        "arrowup": "up", "arrowdown": "down", "page_up": "pageup", "page_down": "pagedown",
    ]

    public static func canonicalName(_ name: String) -> String? {
        let n = name.lowercased()
        if table[n] != nil { return n }
        if let a = aliases[n] { return a }
        return nil
    }

    public static func code(_ name: String) -> UInt16? {
        canonicalName(name).flatMap { table[$0] }
    }
}
