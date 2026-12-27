import CoreGraphics
import XCTest
@testable import KestrelCore

final class CursorShapeTests: XCTestCase {
    private let tip = CGPoint(x: 100, y: 200)

    func testHasSevenPointsStartingAtTheTip() {
        for scale in [CursorShape.defaultScale, 1, 2] {
            let points = CursorShape.points(tip: tip, scale: scale)
            XCTAssertEqual(points.count, 7)
            XCTAssertEqual(points.first, tip)
        }
    }

    func testScaleOneMatchesTheOriginalArrow() {
        XCTAssertEqual(CursorShape.points(tip: tip, scale: 1), [
            CGPoint(x: 100, y: 200),
            CGPoint(x: 100, y: 220),
            CGPoint(x: 105, y: 215),
            CGPoint(x: 109, y: 223),
            CGPoint(x: 112.5, y: 221.5),
            CGPoint(x: 108.5, y: 214),
            CGPoint(x: 115, y: 214),
        ])
    }

    func testDefaultScaleIsSmaller() {
        let points = CursorShape.points(tip: tip, scale: CursorShape.defaultScale)
        let height = points.map(\.y).max()! - points.map(\.y).min()!
        let width = points.map(\.x).max()! - points.map(\.x).min()!
        XCTAssertLessThan(height, 16)
        XCTAssertEqual(height, 14.95, accuracy: 0.001)
        XCTAssertEqual(width, 9.75, accuracy: 0.001)
    }

    func testGlowRadiusScalesWithAMinimum() {
        XCTAssertEqual(CursorShape.glowRadius(scale: 1), 16, accuracy: 0.001)
        XCTAssertEqual(CursorShape.glowRadius(scale: CursorShape.defaultScale), 10.4, accuracy: 0.001)
        XCTAssertEqual(CursorShape.glowRadius(scale: 0.1), 6, accuracy: 0.001)
    }

    func testStrokeWidthScalesWithAMinimum() {
        XCTAssertEqual(CursorShape.strokeWidth(scale: 2), 3.2, accuracy: 0.001)
        XCTAssertEqual(CursorShape.strokeWidth(scale: CursorShape.defaultScale), 1.04, accuracy: 0.001)
        XCTAssertEqual(CursorShape.strokeWidth(scale: 0.1), 1, accuracy: 0.001)
    }
}
