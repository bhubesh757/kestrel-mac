import XCTest
@testable import KestrelCore

/// Accessibility first, "look only when needed": screenshots only on step 1, after open / a failed action /
/// an app switch, on sparse element lists, or after `look`.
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

    func testImageOnlyOnFirstStepThenTextOnly() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        let observer = RecordingObserver()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), observer: observer,
                                  config: config()).run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(imagesSeen(model), [true, false, false])
        XCTAssertEqual(desk.imageRequests, [true, false, false])
        XCTAssertTrue(model.seen[1].last?.text.contains("Screenshot: none this step") ?? false)
        // The step event is still emitted on text-only steps, with empty data.
        XCTAssertTrue(observer.events.contains(.step(2, screenshot: Data())))
        // No text-only step announces a screen capture.
        XCTAssertTrue(observer.events.contains(.status("Reading the window · step 2 of 6")))
        XCTAssertFalse(observer.events.contains(.status("Looking at the screen · step 2 of 6")))
    }

    func testImageAfterOpen() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("open \"Safari\"\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [true, false, true, false])
    }

    func testImageAfterLook() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("look\npress #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        let outcome = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(outcome, .done("ok"))
        XCTAssertEqual(imagesSeen(model), [true, false, true])
        // look ends the step: the line after it does not run.
        XCTAssertEqual(desk.performed, [.pressElement(1)])
    }

    func testImageAfterFailedAction() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        let failing = FailOnceDesktop(desk)
        _ = await Agent(model: model, desktop: failing, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [true, true, false])
    }

    func testImageWhenElementsSparse() async {
        let model = ScriptedModel([.reply("press #7\n"), .reply("done \"ok\"")])
        let desk = ScriptedDesktop()  // one element: sparse
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [true, true])
        // Step 2 read accessibility first, found it sparse, then captured.
        XCTAssertEqual(desk.imageRequests, [true, false, true])
    }

    func testImageAfterAppSwitch() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        desk.onPerform = { desk.appName = "Safari" }
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config()).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [true, true])
    }

    func testAlwaysModeCapturesEveryStep() async {
        let model = ScriptedModel([.reply("press #1\n"), .reply("press #2\n"), .reply("done \"ok\"")])
        let desk = richDesktop()
        _ = await Agent(model: model, desktop: desk, confirmer: FakeConfirmer(true), config: config(.always)).run(task: "x")
        XCTAssertEqual(imagesSeen(model), [true, true, true])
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
