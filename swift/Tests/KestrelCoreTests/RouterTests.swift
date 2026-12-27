import XCTest
@testable import KestrelCore

final class RouterTests: XCTestCase {
    func testChat() {
        for t in ["hi", "What is DNS?", "explain how a VPN works", "tell me a joke", "thanks!", ""] {
            XCTAssertEqual(TaskRouter.classify(t), .chat, t)
        }
    }

    func testSimpleAction() {
        for t in ["open Safari", "go to youtube.com", "play some jazz on Spotify", "search for cats",
                  "Can you open Notes", "please close this window"] {
            XCTAssertEqual(TaskRouter.classify(t), .simpleAction, t)
        }
    }

    func testComplex() {
        for t in ["open Mail and then write to John", "book a table for two tonight",
                  "fill the signup form on this page",
                  "find the cheapest flight from Chennai to Delhi next Friday and add it to my calendar with a reminder please",
                  "open Notes, create a list, add milk"] {
            XCTAssertEqual(TaskRouter.classify(t), .complex, t)
        }
    }
}
