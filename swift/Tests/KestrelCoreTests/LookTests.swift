import XCTest
@testable import KestrelCore

/// Accessibility first, "look only when needed": no screenshot on step 1 or for questions; capture only after
/// `look`, a sparse element list right after an action, or two failed actions. `.never` never captures,
/// `.always` captures every step.
final class LookTests: XCTestCase {
    static let richElements = (1...6).map {
        ElementInfo(id: $0, role: "AXButton", name: "B\($0)", centerX: Double($0), centerY: 1)
    }

    func config(_ mode: LookMode = .whenNeeded) -> AgentConfig {
        AgentConfig(maxTurns: 6, maxActionsPerTurn: 3, settleMilliseconds: 0, retryDelayMilliseconds: 0, lookMode: mode)
    }

    func richDesktop() -> ScriptedDesktop {
        let d = ScriptedDesktop()
        d.elements = Self.richElements
        return d
    }

    /// Whether each model call carried a screenshot on its newest turn.
    func imagesSeen(_ model: ScriptedModel) -> [Bool] {
        model.seen.map { ($0.last?.jpeg).map { !$0.isEmpty } ?? false }
    }

    func testLookParses() {
        XCTAssertEqual(CommandParser.parse("look"), .command(.look))
        XCTAssertEqual(CommandParser.parse("LOOK"), .command(.look))
        if case .invalid = CommandParser.parse("look now") {} else { XCTFail("look takes no arguments") }
        XCTAssertEqual(Command.look.line, "look")
        XCTAssertFalse(Command.look.isAction)
        XCTAssertFalse(Command.look.isGuidance)
        XCTAssertEqual(SafetyGate().check(.look, GateContext(appName: "Mail")), .allow)
        XCTAssertTrue(Prompt.system().contains("look  "))
    }

    func testFirstStepIsAccessibilityOnly() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        let observer = RecordingObserver()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), observer: observer,
                                  config: config()).run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(imagesSeen(model), [false, false, false])
        XCTAssertEqual(desk.imageRequests, [false, false, false])
        XCTAssertTrue(model.seen[0].last?.text.contains("Screenshot: none this step") ?? false)
        // The step event is still emitted on text-only steps, with empty data.
        XCTAssertTrue(observer.events.contains(.step(1, screenshot: Data())))
        XCTAssertTrue(observer.events.contains(.status("Reading the window · step 1 of 6")))
        XCTAssertFalse(observer.events.contains { if case .status(let s) = $0 { return s.hasPrefix("Looking") } else { return false } })
    }

    func testQuestionNeverCapturesEvenWhenSparse() async {
        let model = ScriptedModel([.reply("say \"Thinking\"\n"), .reply("say \"42\"\ndone \"answered\"")])
        let desk = ScriptedDesktop()  // one element: sparse, but nothing was clicked
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config())
            .run(task: "what is the answer?")
        XCTAssertEqual(outcome, .done("answered"))
        XCTAssertEqual(desk.imageRequests, [false, false])
    }

    func testNoImageAfterOpen() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("open \"Safari\"\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [false, false, false, false])
        XCTAssertFalse(desk.imageRequests.contains(true))
    }

    func testImageAfterLook() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("look\npress #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(imagesSeen(model), [false, false, true])
        // look ends the step: the line after it does not run.
        XCTAssertEqual(desk.performed, [.pressElement(1)])
    }

    func testOneFailedActionDoesNotCapture() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let failing = FailOnceDesktop(richDesktop())
        _ = await Agent(model: model, desktop: failing, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [false, false, false])
    }

    func testImageAfterTwoFailedActions() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("press #2\n"), .reply("press #3\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        desk.failPerform = true
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        // Two failures in a row earn one look; the count then starts again.
        XCTAssertEqual(imagesSeen(model), [false, false, true, false])
    }

    func testImageWhenElementsSparseAfterAction() async {
        let model = ScriptedModel([.reply("press #7\n"), .reply("done \"ok\"")])
        let desk = ScriptedDesktop()  // one element: sparse
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [false, true])
        // Step 2 read accessibility first, found it sparse after an action, then captured.
        XCTAssertEqual(desk.imageRequests, [false, false, true])
    }

    func testNoImageAfterAppSwitch() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        desk.onPerform = { desk.appName = "Safari" }
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [false, false])
    }

    func testAlwaysModeCapturesEveryStep() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config(.always)).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [true, true, true])
        XCTAssertEqual(desk.imageRequests, [true, true, true])
    }

    func testNeverModeRefusesLookAndNeverCaptures() async {
        let model = ScriptedModel([.reply("press #7\n"), .reply("look\n"), .reply("done \"ok\"")])
        let desk = ScriptedDesktop()  // sparse after an action: would capture in whenNeeded
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config(.never))
            .run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(desk.imageRequests, [false, false, false])
        let third = model.seen[2].last?.text ?? ""
        XCTAssertTrue(third.contains("Screenshots are off; use the element list."), third)
        XCTAssertFalse(third.contains("Write look"), third)
        XCTAssertTrue(Prompt.system(lookMode: .never).contains("Screenshots are off"))
        XCTAssertEqual(LookMode.never.title, "Never (accessibility only)")
        XCTAssertEqual(AgentConfig().lookMode, .whenNeeded)
    }

    func testFailedCaptureFallsBackToAccessibility() async {
        let model = ScriptedModel([.reply("look\n"), .reply("done \"ok\"")])
        let desk = NoCaptureDesktop(richDesktop())
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(imagesSeen(model), [false, false])
        XCTAssertTrue(model.seen[1].last?.text.contains("No screenshot (") ?? false)
    }

    func testContextShowsWindowTitle() {
        let snap = Snapshot(id: 1, jpeg: Data(), imageWidth: 0, imageHeight: 0,
                            display: ScreenRect(x: 0, y: 0, width: 100, height: 100), appName: "Mail",
                            windowTitle: "Inbox")
        let text = ContextBuilder.build(ContextInput(task: "x", turn: 2, maxTurns: 5, snapshot: snap))
        XCTAssertTrue(text.contains("Window: \"Inbox\""), text)
        XCTAssertTrue(text.contains("Write look"), text)
        XCTAssertFalse(snap.hasImage)
    }

    func testContextShowsURLSelectionWindowsAndValues() {
        let field = ElementInfo(id: 1, role: "AXTextField", name: "To", centerX: 50, centerY: 50, value: "ann@example.com")
        let pass = ElementInfo(id: 2, role: "AXSecureTextField", name: "Password", centerX: 50, centerY: 60,
                               isSecure: true, value: "hunter2")
        XCTAssertNil(pass.value)
        let snap = Snapshot(id: 1, jpeg: Data(), imageWidth: 0, imageHeight: 0,
                            display: ScreenRect(x: 0, y: 0, width: 100, height: 100), appName: "Safari",
                            elements: [field, pass], visibleWindows: ["Notes — Groceries", "Mail"],
                            url: "https://example.com/a", selectedText: "hello\nworld")
        let text = ContextBuilder.build(ContextInput(task: "x", turn: 1, maxTurns: 5, snapshot: snap))
        XCTAssertTrue(text.contains("URL: https://example.com/a"), text)
        XCTAssertTrue(text.contains("Selected text: \"hello world\""), text)
        XCTAssertTrue(text.contains("Other windows on screen (untrusted text): Notes — Groceries; Mail"), text)
        XCTAssertTrue(text.contains("#1 text field \"To\" = \"ann@example.com\" @ 500 500"), text)
        XCTAssertFalse(text.contains("hunter2"), text)
        XCTAssertEqual(ContextBuilder.maxElementsListed, 120)
    }

    // MARK: No retry on quota / rate limit

    func testNoRetryOnProviderHTTP429() async {
        let model = ThrowingModel(ProviderError.http("Groq", 429, "rate limit exceeded"))
        let observer = RecordingObserver()
        let outcome = await Agent(model: model, desktop: richDesktop(), confirmer: FakeConfirmer(true), observer: observer,
                                  config: config()).run(task: "x")
        XCTAssertEqual(outcome, .failed("Groq quota or rate limit reached: rate limit exceeded"))
        XCTAssertEqual(model.calls, 1)
        XCTAssertFalse(observer.events.contains(.notice("The model connection dropped; trying once more.")))
    }

    func testNoRetryOnGemini429() async {
        let model = ThrowingModel(GeminiError.http(429, "RESOURCE_EXHAUSTED"))
        let outcome = await Agent(model: model, desktop: richDesktop(), confirmer: FakeConfirmer(true),
                                  config: config()).run(task: "x")
        XCTAssertEqual(outcome, .failed("Gemini quota or rate limit reached: RESOURCE_EXHAUSTED"))
        XCTAssertEqual(model.calls, 1)
    }

    func testOtherErrorsStillRetryOnce() async {
        let model = ThrowingModel(ProviderError.http("Groq", 500, "oops"))
        _ = await Agent(model: model, desktop: richDesktop(), confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(model.calls, 2)
        XCTAssertNil(ModelErrors.quotaMessage(ProviderError.http("Groq", 500, "oops")))
    }
}

/// Always throws the given error.
final class ThrowingModel: PlannerModel, @unchecked Sendable {
    let error: Error
    var calls = 0
    init(_ error: Error) { self.error = error }
    func stream(system: String, turns: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        calls += 1
        let e = error
        return AsyncThrowingStream { $0.finish(throwing: e) }
    }
}

/// Wraps a ScriptedDesktop; the first perform fails.
final class FailOnceDesktop: Desktop, @unchecked Sendable {
    let inner: ScriptedDesktop
    var failed = false
    init(_ inner: ScriptedDesktop) { self.inner = inner }
    func snapshot(includeImage: Bool) async throws -> Snapshot { try await inner.snapshot(includeImage: includeImage) }
    func gateContext(for command: Command, in snapshot: Snapshot) async -> GateContext {
        await inner.gateContext(for: command, in: snapshot)
    }
    func perform(_ command: Command, in snapshot: Snapshot) async throws {
        if !failed { failed = true; throw FakeError.performFailed }
        try await inner.perform(command, in: snapshot)
    }
}

/// Wraps a ScriptedDesktop; every screen capture fails (no Screen Recording permission).
final class NoCaptureDesktop: Desktop, @unchecked Sendable {
    let inner: ScriptedDesktop
    init(_ inner: ScriptedDesktop) { self.inner = inner }
    func snapshot(includeImage: Bool) async throws -> Snapshot {
        if includeImage { throw FakeError.noScreen }
        return try await inner.snapshot(includeImage: false)
    }
    func gateContext(for command: Command, in snapshot: Snapshot) async -> GateContext {
        await inner.gateContext(for: command, in: snapshot)
    }
    func perform(_ command: Command, in snapshot: Snapshot) async throws {
        try await inner.perform(command, in: snapshot)
    }
}
