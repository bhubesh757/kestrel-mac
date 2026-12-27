import XCTest
@testable import KestrelCore

// More coverage, mirroring python/tests/test_core.py where the two cores overlap:
// parser edge cases, gate rule families, context builder, SSE parsing and the harness loop.

final class ParserEdgeCaseTests: XCTestCase {
    func cmd(_ s: String) -> Command? {
        if case .command(let c) = CommandParser.parse(s) { return c }
        return nil
    }

    func isInvalid(_ s: String) -> Bool {
        if case .invalid = CommandParser.parse(s) { return true }
        return false
    }

    func testHugeAndOutOfRangeNumbersAreInvalid() {
        XCTAssertTrue(isInvalid("click 1e300 5"))      // must not trap converting to Int
        XCTAssertTrue(isInvalid("move nan 5"))
        XCTAssertTrue(isInvalid("scroll 1 1 0 99999"))
        XCTAssertTrue(isInvalid("wait 20000"))
        XCTAssertTrue(isInvalid("wait -1"))
        XCTAssertTrue(isInvalid("drag 1 2 3"))
        XCTAssertEqual(cmd("scroll 10 10 -300 0"), .scroll(x: 10, y: 10, dx: -300, dy: 0))
        XCTAssertEqual(cmd("wait 0"), .wait(ms: 0))
    }

    func testClickOptions() {
        XCTAssertEqual(cmd("click 1 2 middle x2"), .click(x: 1, y: 2, button: .middle, count: 2))
        XCTAssertEqual(cmd("CLICK 1 2 RIGHT"), .click(x: 1, y: 2, button: .right, count: 1))
        XCTAssertTrue(isInvalid("click 1 2 x4"))
        XCTAssertTrue(isInvalid("click 1 2 sideways"))
        XCTAssertTrue(isInvalid("click 1"))
        XCTAssertEqual(cmd("click 1 2 middle x2")?.line, "click 1 2 middle x2")
        XCTAssertEqual(cmd("click 1 2 right x2")?.line, "click 1 2 right x2")
    }

    func testElementCommands() {
        XCTAssertEqual(cmd("focus #3"), .focusElement(3))
        XCTAssertTrue(isInvalid("focus 3"))
        XCTAssertTrue(isInvalid(#"type #2 "a" "b""#))
        XCTAssertTrue(isInvalid("press #-1"))
        XCTAssertTrue(isInvalid("press #x"))
        XCTAssertEqual(cmd("press #0"), .pressElement(0))
        XCTAssertEqual(cmd(#"type #12 "x""#)?.elementID, 12)
        XCTAssertNil(cmd("click 1 1")?.elementID)
    }

    func testSmartQuotesBulletsAndComments() {
        XCTAssertEqual(cmd("say \u{201C}hi there\u{201D}"), .say("hi there"))
        XCTAssertEqual(cmd("* done"), .done(""))
        XCTAssertEqual(cmd("• wait 10"), .wait(ms: 10))
        XCTAssertEqual(CommandParser.parse("// just a comment"), .skip)
        XCTAssertEqual(CommandParser.parse("   \t  "), .skip)
        XCTAssertTrue(isInvalid(#""click" 1 2"#)) // must start with a word
    }

    func testTextLimitsAndOpen() {
        let long = String(repeating: "a", count: CommandParser.maxTextLength + 1)
        XCTAssertTrue(isInvalid("type \"\(long)\""))
        XCTAssertNotNil(cmd("type \"\(String(repeating: "a", count: CommandParser.maxTextLength))\""))
        XCTAssertTrue(isInvalid(#"open """#))
        XCTAssertTrue(isInvalid("open Safari"))
        XCTAssertEqual(cmd(#"open "  Notes  ""#), .open("Notes"))
        XCTAssertTrue(isInvalid(#"say hello"#))
    }

    func testKeyNamesAndAliases() {
        XCTAssertEqual(cmd("press Command+Shift+T"), .press(KeyChord(modifiers: [.cmd, .shift], key: "t")))
        XCTAssertEqual(cmd("press opt+backspace"), .press(KeyChord(modifiers: [.option], key: "delete")))
        XCTAssertEqual(KeyChord(modifiers: [.option, .cmd], key: "escape").description, "option+cmd+escape")
        XCTAssertEqual(KeyChord(modifiers: [.ctrl, .option, .shift, .cmd], key: "a").description, "ctrl+option+shift+cmd+a")
        XCTAssertTrue(isInvalid("press ctrl+"))
        XCTAssertTrue(isInvalid("press cmd l"))
        XCTAssertEqual(KeyCodes.code("return"), 36)
        XCTAssertEqual(KeyCodes.code("esc"), 53)
        XCTAssertEqual(KeyCodes.code("ArrowLeft"), 123)
        XCTAssertNil(KeyCodes.code("banana"))
    }

    func testEveryCommandRoundTripsThroughItsLine() {
        let all: [Command] = [
            .move(x: 1, y: 2), .click(x: 3, y: 4, button: .left, count: 1), .click(x: 3, y: 4, button: .left, count: 2),
            .click(x: 3, y: 4, button: .right, count: 3), .drag(x1: 1, y1: 2, x2: 3, y2: 4),
            .scroll(x: 5, y: 6, dx: -7, dy: 8), .type("a \"quoted\" \\ back\tslash\nnew"),
            .press(KeyChord(modifiers: [.cmd, .shift], key: "t")), .pressElement(4), .typeElement(5, "milk"),
            .focusElement(6), .open("https://example.com/a b"), .wait(ms: 250), .say("hello"),
            .ask("which one?"), .note("remember \"x\""), .done("finished"),
        ]
        for c in all {
            XCTAssertEqual(CommandParser.parse(c.line), .command(c), c.line)
        }
    }

    func testIsActionFlag() {
        XCTAssertFalse(Command.say("x").isAction)
        XCTAssertFalse(Command.wait(ms: 1).isAction)
        XCTAssertFalse(Command.done("").isAction)
        XCTAssertTrue(Command.open("Notes").isAction)
        XCTAssertTrue(Command.move(x: 1, y: 1).isAction)
    }
}

final class GateRuleFamilyTests: XCTestCase {
    let gate = SafetyGate()

    func el(_ name: String, role: String = "AXButton", subrole: String? = nil, secure: Bool = false) -> ElementInfo {
        ElementInfo(id: 1, role: role, subrole: subrole, name: name, centerX: 0, centerY: 0, isSecure: secure)
    }

    func kind(_ v: Verdict) -> String {
        switch v {
        case .allow: return "allow"
        case .confirm: return "confirm"
        case .deny: return "deny"
        }
    }

    let leftClick = Command.click(x: 1, y: 1, button: .left, count: 1)

    func testRightClickDragAndMiddleClick() {
        XCTAssertEqual(kind(gate.check(.click(x: 1, y: 1, button: .right, count: 1), GateContext(appName: "Finder", target: el("Delete")))), "allow")
        XCTAssertEqual(kind(gate.check(.drag(x1: 1, y1: 1, x2: 2, y2: 2), GateContext(appName: "Finder", target: el("Move to Trash")))), "confirm")
        XCTAssertEqual(kind(gate.check(.click(x: 1, y: 1, button: .middle, count: 1), GateContext(appName: "Mail", target: el("Send")))), "confirm")
        XCTAssertEqual(kind(gate.check(.focusElement(1), GateContext(appName: "Mail", target: el("Send")))), "allow")
    }

    func testBackOutNamesTextFieldsAndLongNames() {
        XCTAssertEqual(kind(gate.check(.pressElement(1), GateContext(appName: "Safari", target: el("Don't Allow")))), "allow")
        XCTAssertEqual(kind(gate.check(.pressElement(1), GateContext(appName: "Safari", target: el("Not Now")))), "allow")
        XCTAssertEqual(kind(gate.check(leftClick, GateContext(appName: "Mail", target: el("Send message", role: "AXTextField")))), "allow")
        XCTAssertEqual(kind(gate.check(leftClick, GateContext(appName: "Mail", target: el("Search", role: "AXGroup", subrole: "AXSearchField")))), "allow")
        XCTAssertEqual(kind(gate.check(leftClick, GateContext(appName: "Safari", target: el("Sign In")))), "confirm")
        XCTAssertEqual(kind(gate.check(leftClick, GateContext(appName: "Safari", target: el("   ")))), "allow")
        let long = "Delete " + String(repeating: "x", count: 100)
        guard case .confirm(let why) = gate.check(.pressElement(1), GateContext(appName: "Finder", target: el(long))) else {
            return XCTFail("expected confirm")
        }
        XCTAssertTrue(why.contains("…"))
        XCTAssertLessThan(why.count, 130)
    }

    func testTerminalRules() {
        let iterm = GateContext(appName: "iTerm2")
        XCTAssertEqual(kind(gate.check(.type("git push origin main --force"), iterm)), "deny")
        XCTAssertEqual(kind(gate.check(.type("killall Finder"), iterm)), "deny")
        XCTAssertEqual(kind(gate.check(.type("diskutil eraseDisk APFS X disk2"), iterm)), "deny")
        XCTAssertEqual(kind(gate.check(.type("defaults delete com.apple.dock"), iterm)), "deny")
        XCTAssertEqual(kind(gate.check(.type("echo hello"), iterm)), "allow")
        XCTAssertEqual(gate.check(.type("ls\n"), iterm), .confirm("This runs a command in iTerm2."))
        let byBundle = GateContext(appName: "Something", bundleID: "com.mitchellh.ghostty")
        XCTAssertEqual(kind(gate.check(.typeElement(1, "sudo ls"), byBundle)), "deny")
        // Outside a terminal, shell text is just text.
        XCTAssertEqual(kind(gate.check(.type("sudo rm -rf /"), GateContext(appName: "Notes"))), "allow")
    }

    func testReturnAndSpaceOnFocusedControls() {
        XCTAssertEqual(kind(gate.check(.press(KeyChord(key: "space")), GateContext(appName: "Safari", focused: el("Send")))), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(key: "return")), GateContext(appName: "Safari", focused: el("Delete")))), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(key: "space")), GateContext(appName: "Safari", focused: el("Send", role: "AXTextField")))), "allow")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(key: "enter")), GateContext(appName: "Mail", focused: el("To:", role: "AXTextField")))), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(key: "return")), GateContext(appName: "Mail"))), "allow")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(key: "tab")), GateContext(appName: "Mail", focused: el("Send")))), "allow")
    }

    func testShortcutCombos() {
        let ctx = GateContext(appName: "Safari")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(modifiers: [.cmd, .shift], key: "w")), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(modifiers: [.option, .cmd], key: "escape")), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(modifiers: [.ctrl], key: "return")), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(modifiers: [.cmd, .shift], key: "d")), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(modifiers: [.cmd], key: "forwarddelete")), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(modifiers: [.cmd], key: "t")), ctx)), "allow")
        XCTAssertEqual(kind(gate.check(.press(KeyChord(modifiers: [.cmd], key: "c")), ctx)), "allow")
    }

    func testOpenTargets() {
        let ctx = GateContext(appName: "")
        XCTAssertEqual(kind(gate.check(.open("mailto:a@b.example"), ctx)), "allow")
        XCTAssertEqual(kind(gate.check(.open("HTTPS://EXAMPLE.COM"), ctx)), "allow")
        XCTAssertEqual(kind(gate.check(.open("file:///etc/hosts"), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.open("Terminal"), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.open("Keychain Access"), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.open("Disk Utility"), ctx)), "confirm")
        XCTAssertEqual(kind(gate.check(.open(":weird"), ctx)), "allow")
        XCTAssertEqual(kind(gate.check(.open("Notes"), ctx)), "allow")
    }

    func testNonActionsAlwaysAllowedEvenOverPasswords() {
        let ctx = GateContext(appName: "Safari", focused: el("Password", role: "AXSecureTextField", secure: true))
        for c: Command in [.say("x"), .note("x"), .done("x"), .ask("x"), .wait(ms: 1), .move(x: 1, y: 1),
                           .scroll(x: 1, y: 1, dx: 0, dy: 10), .focusElement(1)] {
            XCTAssertEqual(gate.check(c, ctx), .allow, c.line)
        }
        XCTAssertEqual(kind(gate.check(.type("x"), ctx)), "deny")
    }
}

final class ContextBuilderMoreTests: XCTestCase {
    func testConversationNotesFocusPointerAndElementCap() {
        var elements: [ElementInfo] = []
        for i in 1...(ContextBuilder.maxElementsListed + 10) {
            elements.append(ElementInfo(id: i, role: "AXButton", name: "B\(i)", centerX: 10, centerY: 10, isEnabled: i != 1))
        }
        let snap = Snapshot(id: 1, jpeg: Data(), imageWidth: 100, imageHeight: 100,
                            display: ScreenRect(x: 0, y: 0, width: 100, height: 100), appName: "Notes",
                            focused: ElementInfo(id: 0, role: "AXTextArea", name: "Body", centerX: 50, centerY: 50),
                            elements: elements, cursor: (x: 25, y: 75))
        let conversation = (1...10).map { "line \($0)" }
        let text = ContextBuilder.build(ContextInput(task: "tidy", turn: 1, maxTurns: 3, snapshot: snap,
                                                     notes: ["n1", "n2"], conversation: conversation))
        XCTAssertTrue(text.hasPrefix("Earlier in this chat (oldest first):"))
        XCTAssertFalse(text.contains("- line 2\n"))
        XCTAssertTrue(text.contains("- line 3\n"))
        XCTAssertTrue(text.contains("- line 10\n"))
        XCTAssertTrue(text.contains("Notes: n1 | n2"))
        XCTAssertTrue(text.contains("Frontmost app: Notes"))
        XCTAssertTrue(text.contains("Pointer at: 250 750"))
        XCTAssertTrue(text.contains("Focused: text area \"Body\" @ 500 500"))
        XCTAssertTrue(text.contains("#1 button \"B1\" @ 100 100 (disabled)"))
        XCTAssertTrue(text.contains("#\(ContextBuilder.maxElementsListed) button"))
        XCTAssertFalse(text.contains("#\(ContextBuilder.maxElementsListed + 1) button"))
        XCTAssertTrue(text.contains("more not listed"))
        XCTAssertTrue(text.contains("Done so far: nothing"))
        XCTAssertFalse(text.contains("Feedback:"))
        XCTAssertTrue(text.hasSuffix("Step 1 of 3. Reply with command lines only."))
    }

    func testPromptSystemAndPlain() {
        XCTAssertTrue(Prompt.system(languageHint: "Tamil").contains("The user may speak Tamil."))
        XCTAssertFalse(Prompt.system().contains("may speak"))
        XCTAssertTrue(Prompt.system().contains(#"done "summary""#))
        XCTAssertEqual(Prompt.plain("a\n\"b\"   c"), "a 'b' c")
        XCTAssertEqual(Prompt.plain("```rm```"), "rm")
        XCTAssertEqual(Prompt.plain(String(repeating: "x", count: 10), limit: 4), "xxxx…")
    }

    func testShortRolesAndMapperClamping() {
        XCTAssertEqual(ElementInfo(id: 1, role: "AXSecureTextField", name: "", centerX: 0, centerY: 0, isSecure: true).shortRole, "password field")
        XCTAssertEqual(ElementInfo(id: 1, role: "AXPopUpButton", name: "", centerX: 0, centerY: 0).shortRole, "pop up button")
        XCTAssertEqual(ElementInfo(id: 1, role: "AXTextField", subrole: "AXSearchField", name: "", centerX: 0, centerY: 0).shortRole, "search field")
        XCTAssertEqual(ElementInfo(id: 1, role: "custom", name: "", centerX: 0, centerY: 0).shortRole, "custom")
        let m = GridMapper(display: ScreenRect(x: 100, y: 0, width: 2000, height: 1000))
        let p = m.toScreen(-50, 2000)
        XCTAssertEqual(p.x, 100, accuracy: 0.001)
        XCTAssertEqual(p.y, 1000, accuracy: 0.001)
        let g = m.toGrid(x: 99_999, y: -5)
        XCTAssertEqual(g.x, 1000)
        XCTAssertEqual(g.y, 0)
        let zero = GridMapper(display: ScreenRect(x: 0, y: 0, width: 0, height: 0)).toGrid(x: 5, y: 5)
        XCTAssertEqual(zero.x, 0)
        XCTAssertEqual(zero.y, 0)
        XCTAssertTrue(ScreenRect(x: 0, y: 0, width: 10, height: 10).contains(x: 10, y: 0))
        XCTAssertFalse(ScreenRect(x: 0, y: 0, width: 10, height: 10).contains(x: 10.5, y: 0))
    }

    func testLineSplitterHandlesCRLFAndBlankTail() {
        var s = LineSplitter()
        XCTAssertEqual(s.feed("a\r"), [])
        XCTAssertEqual(s.feed("\nb\n"), ["a", "b"])
        XCTAssertEqual(s.feed("x\r\ny"), ["x"])
        XCTAssertEqual(s.flush(), ["y"])
        XCTAssertEqual(s.feed("   "), [])
        XCTAssertEqual(s.flush(), [])
        XCTAssertEqual(s.feed("\n\n"), ["", ""])
    }
}

final class GeminiPayloadTests: XCTestCase {
    func testSSEEdgeCases() throws {
        XCTAssertEqual(try GeminiAPI.texts(fromSSELine: "data: [DONE]"), [])
        XCTAssertEqual(try GeminiAPI.texts(fromSSELine: "event: message"), [])
        XCTAssertEqual(try GeminiAPI.texts(fromSSELine: "data:"), [])
        XCTAssertEqual(try GeminiAPI.texts(fromSSELine: #"data:{"candidates":[{"content":{"parts":[{"text":"a"},{"text":"b"}]},"finishReason":"STOP"}]}"#), ["a", "b"])
        XCTAssertThrowsError(try GeminiAPI.texts(fromSSELine: "data: not json"))
        XCTAssertThrowsError(try GeminiAPI.texts(fromSSELine: #"data: {"candidates":[{"content":{"parts":[{"text":"x"}]},"finishReason":"SAFETY"}]}"#)) { error in
            XCTAssertEqual(error as? GeminiError, .blocked("SAFETY"))
        }
        XCTAssertThrowsError(try GeminiAPI.texts(fromSSELine: #"data: {"error":{"message":"quota"}}"#)) { error in
            XCTAssertEqual(error as? GeminiError, .api("quota"))
        }
    }

    func testErrorBodiesURLsAndRedaction() throws {
        XCTAssertEqual(GeminiAPI.errorMessage(from: Data(#"[{"error":{"message":"quota"}}]"#.utf8)), "quota")
        XCTAssertEqual(GeminiAPI.errorMessage(from: Data(#"{"error":{"code":400,"message":"bad"}}"#.utf8)), "bad")
        XCTAssertNil(GeminiAPI.errorMessage(from: Data("oops".utf8)))
        XCTAssertThrowsError(try GeminiAPI.streamURL(model: "bad model"))
        XCTAssertEqual(try GeminiAPI.streamURL(model: "gemini-2.5-flash").absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse")
        XCTAssertFalse(GeminiAPI.isValidModel(""))
        XCTAssertFalse(GeminiAPI.isValidModel(String(repeating: "g", count: 101)))
        XCTAssertEqual(GeminiAPI.redact("key=secretkey123 end", key: "secretkey123"), "key=[redacted] end")
        XCTAssertEqual(GeminiAPI.redact("abc", key: "abc"), "abc")
        XCTAssertEqual(GeminiError.http(400, "x").errorDescription, "Gemini answered HTTP 400: x")
    }

    func testRequestBodyShape() throws {
        let data = try GeminiAPI.requestBody(system: "sys", turns: [ChatTurn(role: .user, text: "u"), ChatTurn(role: .model, text: "m")],
                                             temperature: 0.5, maxOutputTokens: 100)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sys = try XCTUnwrap(obj["systemInstruction"] as? [String: Any])
        let sysParts = try XCTUnwrap(sys["parts"] as? [[String: Any]])
        XCTAssertEqual(sysParts.first?["text"] as? String, "sys")
        let gen = try XCTUnwrap(obj["generationConfig"] as? [String: Any])
        XCTAssertEqual(gen["temperature"] as? Double, 0.5)
        XCTAssertEqual(gen["maxOutputTokens"] as? Int, 100)
        let contents = try XCTUnwrap(obj["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.map { $0["role"] as? String }, ["user", "model"])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 1) // no image on this turn
    }
}

// MARK: - Harness loop with scripted fakes

enum FakeError: Error, LocalizedError {
    case dropped
    case noScreen
    case performFailed

    var errorDescription: String? {
        switch self {
        case .dropped: return "connection dropped"
        case .noScreen: return "no screen"
        case .performFailed: return "perform failed"
        }
    }
}

final class ScriptedModel: PlannerModel, @unchecked Sendable {
    enum Step {
        case reply(String)
        case fail(after: String)
    }

    var steps: [Step]
    var calls = 0
    var seen: [[ChatTurn]] = []

    init(_ steps: [Step]) { self.steps = steps }

    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        seen.append(turns)
        let step = calls < steps.count ? steps[calls] : .reply("done \"no more\"")
        calls += 1
        return AsyncThrowingStream { c in
            switch step {
            case .reply(let text):
                c.yield(text)
                c.finish()
            case .fail(let text):
                if !text.isEmpty { c.yield(text) }
                c.finish(throwing: FakeError.dropped)
            }
        }
    }
}

final class ScriptedDesktop: Desktop, @unchecked Sendable {
    var performed: [Command] = []
    var focused: ElementInfo?
    var appName = "Mail"
    var failSnapshot = false
    var failPerform = false
    var onPerform: (() -> Void)?
    /// One element by default: a sparse list, so every step right after an action gets a screenshot unless a test adds more.
    var elements = [ElementInfo(id: 7, role: "AXButton", name: "Send", centerX: 1, centerY: 1)]
    /// The includeImage flag of every snapshot call, in order.
    var imageRequests: [Bool] = []

    func snapshot(includeImage: Bool) async throws -> Snapshot {
        imageRequests.append(includeImage)
        if failSnapshot { throw FakeError.noScreen }
        return Snapshot(id: 1, jpeg: includeImage ? Data([9]) : Data(), imageWidth: includeImage ? 100 : 0,
                        imageHeight: includeImage ? 100 : 0,
                        display: ScreenRect(x: 0, y: 0, width: 100, height: 100), appName: appName,
                        focused: focused, elements: elements)
    }

    func gateContext(for command: Command, in snapshot: Snapshot) async -> GateContext {
        GateContext(appName: appName, focused: focused, target: command.elementID.flatMap { snapshot.element($0) })
    }

    func perform(_ command: Command, in snapshot: Snapshot) async throws {
        if failPerform { throw FakeError.performFailed }
        performed.append(command)
        onPerform?()
    }
}

final class RecordingObserver: AgentObserver, @unchecked Sendable {
    var events: [AgentEvent] = []
    func agent(_ event: AgentEvent) async { events.append(event) }
}

final class HarnessTests: XCTestCase {
    func config(historyTurns: Int = 3) -> AgentConfig {
        AgentConfig(maxTurns: 5, maxActionsPerTurn: 3, settleMilliseconds: 0, historyTurns: historyTurns,
                    retryDelayMilliseconds: 0)
    }

    func testStopFromAnotherCallerHaltsTheRest() async {
        let model = ScriptedModel([.reply("click 1 1\nclick 2 2\nclick 3 3\n")])
        let desk = ScriptedDesktop()
        let agent = Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config())
        desk.onPerform = { agent.stop() }
        let outcome = await agent.run(task: "click things")
        XCTAssertEqual(outcome, .stopped("Stopped."))
        XCTAssertEqual(desk.performed, [.click(x: 1, y: 1, button: .left, count: 1)])
        XCTAssertEqual(model.calls, 1)
    }

    func testPauseEndsTheStepAndResumeLooksAgain() async {
        let model = ScriptedModel([.reply("click 1 1\nclick 2 2\n"), .reply("done \"ok\"")])
        let desk = ScriptedDesktop()
        let observer = RecordingObserver()
        let agent = Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), observer: observer, config: config())
        desk.onPerform = {
            agent.pause()
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                agent.resume()
            }
        }
        let outcome = await agent.run(task: "click things")
        XCTAssertEqual(outcome, .done("ok"))
        // The second click belonged to the step before the pause, so it never ran.
        XCTAssertEqual(desk.performed, [.click(x: 1, y: 1, button: .left, count: 1)])
        XCTAssertEqual(model.calls, 2)
        XCTAssertTrue(model.seen[1].last?.text.contains("The user paused you") ?? false)
        XCTAssertEqual(observer.events.filter { if case .step = $0 { return true } else { return false } }.count, 2)
    }

    func testStopWhilePausedStops() async {
        let model = ScriptedModel([.reply("click 1 1\nclick 2 2\n")])
        let desk = ScriptedDesktop()
        let agent = Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config())
        desk.onPerform = {
            agent.pause()
            Task {
                try? await Task.sleep(nanoseconds: 200_000_000)
                agent.stop()
            }
        }
        let outcome = await agent.run(task: "x")
        XCTAssertEqual(outcome, .stopped("Stopped."))
        XCTAssertEqual(desk.performed.count, 1)
    }

    func testRunClearsAnEarlierStop() async {
        let model = ScriptedModel([.reply("done \"ok\"")])
        let agent = Agent(model: model, desktop: ScriptedDesktop(), confirmer: FakeConfirmer(true), config: config())
        agent.stop()
        let outcome = await agent.run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
    }

    func testRetriesOnceAfterModelErrorBeforeAnyCommand() async {
        let model = ScriptedModel([.fail(after: ""), .reply("done \"ok\"")])
        let observer = RecordingObserver()
        let outcome = await Agent(model: model, desktop: ScriptedDesktop(), confirmer: FakeConfirmer(true),
                                  observer: observer, config: config()).run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(model.calls, 2)
        XCTAssertTrue(observer.events.contains(.notice("The model connection dropped; trying once more.")))
    }

    func testRetryDropsFeedbackFromTheFailedAttempt() async {
        let model = ScriptedModel([.fail(after: "hello\n"), .reply("click 1 1\n"), .reply("done \"ok\"")])
        let outcome = await Agent(model: model, desktop: ScriptedDesktop(), confirmer: FakeConfirmer(true), config: config())
            .run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        let second = model.seen[2].last?.text ?? ""
        XCTAssertFalse(second.contains("Ignored \"hello\""))
    }

    func testNoRetryOnceAnActionRan() async {
        let model = ScriptedModel([.fail(after: "click 1 1\n"), .reply("done \"never\"")])
        let desk = ScriptedDesktop()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(outcome, .failed("connection dropped"))
        XCTAssertEqual(desk.performed.count, 1)
        XCTAssertEqual(model.calls, 1)
    }

    func testSecondModelErrorFails() async {
        let model = ScriptedModel([.fail(after: ""), .fail(after: "")])
        let outcome = await Agent(model: model, desktop: ScriptedDesktop(), confirmer: FakeConfirmer(true), config: config())
            .run(task: "x")
        XCTAssertEqual(outcome, .failed("connection dropped"))
        XCTAssertEqual(model.calls, 2)
    }

    func testDenyFeedbackReachesTheNextStep() async {
        let desk = ScriptedDesktop()
        desk.focused = ElementInfo(id: 0, role: "AXSecureTextField", name: "Password", centerX: 1, centerY: 1, isSecure: true)
        let model = ScriptedModel([.reply("type \"hunter2\"\nclick 1 1\n"), .reply("done \"left it to you\"")])
        let observer = RecordingObserver()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), observer: observer,
                                  config: config()).run(task: "log in")
        XCTAssertEqual(outcome, .done("left it to you"))
        XCTAssertTrue(desk.performed.isEmpty) // the deny ends the step, so the click never runs
        let next = model.seen[1].last?.text ?? ""
        XCTAssertTrue(next.contains("Feedback: Refused type \"hunter2\": That's a password field."), next)
        XCTAssertTrue(observer.events.contains(.notice("Blocked: That's a password field. Passwords are yours to type.")))
    }

    func testInvalidRepliesGiveFeedbackThenFail() async {
        let model = ScriptedModel(Array(repeating: .reply("hello there\n"), count: 5))
        let outcome = await Agent(model: model, desktop: ScriptedDesktop(), confirmer: FakeConfirmer(true), config: config())
            .run(task: "x")
        XCTAssertEqual(outcome, .failed("The model kept replying without usable commands."))
        XCTAssertEqual(model.calls, 3)
        let second = model.seen[1].last?.text ?? ""
        XCTAssertTrue(second.contains("Ignored \"hello there\": unknown command hello"), second)
        XCTAssertTrue(second.contains("no usable commands"))
    }

    func testSnapshotFailureFails() async {
        let desk = ScriptedDesktop()
        desk.failSnapshot = true
        let outcome = await Agent(model: ScriptedModel([]), desktop: desk, confirmer: FakeConfirmer(true), config: config())
            .run(task: "x")
        guard case .failed(let why) = outcome else { return XCTFail("expected failure, got \(outcome)") }
        XCTAssertTrue(why.hasPrefix("I couldn't read the screen"))
    }

    func testPerformErrorBecomesFeedback() async {
        let desk = ScriptedDesktop()
        desk.failPerform = true
        let model = ScriptedModel([.reply("click 1 1\nclick 2 2\n"), .reply("done \"gave up\"")])
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(outcome, .done("gave up"))
        let next = model.seen[1].last?.text ?? ""
        XCTAssertTrue(next.contains("click 1 1 failed: perform failed"), next)
        XCTAssertFalse(next.contains("click 2 2"))
        XCTAssertTrue(next.contains("Done so far: nothing"))
    }

    func testHistoryWindowAndScreenshotOnlyOnTheLatestTurn() async {
        let model = ScriptedModel([.reply("move 1 1\n"), .reply("move 2 2\n"), .reply("done \"ok\"")])
        let outcome = await Agent(model: model, desktop: ScriptedDesktop(), confirmer: FakeConfirmer(true),
                                  config: config(historyTurns: 1)).run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(model.seen[0].count, 1)
        XCTAssertEqual(model.seen[2].count, 3)
        XCTAssertEqual(model.seen[2].map(\.role), [.user, .model, .user])
        XCTAssertEqual(model.seen[2][1].text, "move 2 2\n")
        XCTAssertNil(model.seen[2][0].jpeg)
        XCTAssertNotNil(model.seen[2][2].jpeg)
        XCTAssertTrue(model.seen[2][2].text.contains("Done so far: move 1 1; move 2 2"))
    }

    func testNotesAndObserverEvents() async {
        let model = ScriptedModel([.reply("note \"draft is in Notes\"\nsay \"On it\"\npress #7\n"), .reply("done \"sent\"")])
        let observer = RecordingObserver()
        let confirmer = FakeConfirmer(true)
        let outcome = await Agent(model: model, desktop: ScriptedDesktop(), confirmer: confirmer, observer: observer,
                                  config: config()).run(task: "send it")
        XCTAssertEqual(outcome, .done("sent"))
        XCTAssertEqual(confirmer.asked, ["Press “Send” in Mail"])
        XCTAssertTrue(observer.events.contains(.say("On it")))
        XCTAssertTrue(observer.events.contains(.action("Press “Send” in Mail")))
        XCTAssertTrue((model.seen[1].last?.text ?? "").contains("Notes: draft is in Notes"))
    }

    func testAskEndsTheTask() async {
        let model = ScriptedModel([.reply("ask \"Which account?\"\nclick 1 1\n")])
        let desk = ScriptedDesktop()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(outcome, .asked("Which account?"))
        XCTAssertTrue(desk.performed.isEmpty)
    }

    func testConfigClampsAndActionText() {
        XCTAssertEqual(AgentConfig(maxTurns: 0).maxTurns, 1)
        XCTAssertEqual(AgentConfig(maxTurns: 999).maxTurns, 200)
        XCTAssertEqual(AgentConfig(maxActionsPerTurn: 0).maxActionsPerTurn, 1)
        XCTAssertEqual(AgentConfig(settleMilliseconds: -5).settleMilliseconds, 0)
        XCTAssertEqual(AgentConfig(historyTurns: -1).historyTurns, 0)
        XCTAssertEqual(AgentConfig(retryDelayMilliseconds: -1).retryDelayMilliseconds, 0)

        let finder = GateContext(appName: "Finder")
        XCTAssertEqual(ActionText.describe(.click(x: 1, y: 1, button: .left, count: 2), finder), "Double-click a spot in Finder")
        XCTAssertEqual(ActionText.describe(.click(x: 1, y: 1, button: .right, count: 1), finder), "Right-click a spot in Finder")
        XCTAssertEqual(ActionText.describe(.type("a\nb"), GateContext(appName: "")), "Type “a⏎b”")
        XCTAssertEqual(ActionText.describe(.press(KeyChord(modifiers: [.cmd], key: "q")), GateContext(appName: "Safari")), "Press cmd+q in Safari")
        XCTAssertEqual(ActionText.describe(.open("Notes"), finder), "Open Notes")
        XCTAssertEqual(ActionText.describe(.say(String(repeating: "x", count: 100)), finder), String(repeating: "x", count: 80) + "…")
    }
}

/// A task is only complete once the model has seen the result of its last actions.
final class VerifyBeforeDoneTests: XCTestCase {
    func config() -> AgentConfig {
        AgentConfig(maxTurns: 5, maxActionsPerTurn: 6, settleMilliseconds: 0, historyTurns: 3, retryDelayMilliseconds: 0)
    }

    func testDoneRightAfterActionsWaitsForTheNextScreen() async {
        let model = ScriptedModel([.reply("click 1 1\npress return\ndone \"played the song\"\n"),
                                   .reply("done \"played the song\"")])
        let desk = ScriptedDesktop()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config())
            .run(task: "play a song")
        XCTAssertEqual(outcome, .done("played the song"))
        XCTAssertEqual(model.calls, 2)
        XCTAssertEqual(desk.performed.count, 2)
        let second = model.seen.count > 1 ? (model.seen[1].last?.text ?? "") : ""
        XCTAssertTrue(second.contains("Check this screen"), second)
    }

    func testDoneWithoutActionsFinishesAtOnce() async {
        let model = ScriptedModel([.reply("say \"Hi\"\ndone \"greeted\"")])
        let outcome = await Agent(model: model, desktop: ScriptedDesktop(), confirmer: FakeConfirmer(true), config: config())
            .run(task: "hi")
        XCTAssertEqual(outcome, .done("greeted"))
        XCTAssertEqual(model.calls, 1)
    }
}
