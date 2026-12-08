import XCTest
@testable import UIKit

final class UIBezierPathTests: XCTestCase {
    private let outer = CGRect(x: 0, y: 0, width: 200, height: 100)
    private let inner = CGRect(x: 50, y: 22, width: 100, height: 56)

    func testAReversedRoundedRectInsideARectIsAHole() {
        let path = UIBezierPath(rect: outer)
        path.append(UIBezierPath(roundedRect: inner, cornerRadius: 28).reversing())

        XCTAssertEqual(path.cgPath.boundingBox, outer)
        XCTAssertEqual(path.cgPath.cornerRadius, 0)
        XCTAssertEqual(path.cgPath.hole?.rect, inner)
        XCTAssertEqual(path.cgPath.hole?.cornerRadius, 28)
    }

    func testARoundedRectInsideARectInTheSameDirectionIsNoHole() {
        let path = UIBezierPath(rect: outer)
        path.append(UIBezierPath(roundedRect: inner, cornerRadius: 28))

        XCTAssertEqual(path.cgPath.boundingBox, outer)
        XCTAssertNil(path.cgPath.hole)
    }

    func testAReversedRectAroundARoundedRectCutsItOut() {
        let path = UIBezierPath(roundedRect: inner, cornerRadius: 28)
        path.append(UIBezierPath(rect: outer).reversing())

        XCTAssertEqual(path.cgPath.boundingBox, outer)
        XCTAssertEqual(path.cgPath.hole?.rect, inner)
    }

    func testAnEmptyReversedRoundedRectIsNoHole() {
        let path = UIBezierPath(rect: outer)
        path.append(UIBezierPath(roundedRect: .zero, cornerRadius: 0).reversing())

        XCTAssertNil(path.cgPath.hole)
    }
}
