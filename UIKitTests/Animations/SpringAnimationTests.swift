//
//  SpringAnimationTests.swift
//  UIKitTests
//
//  Runs against iOS's UIKit and ours, the expected values are what iOS uses.
//

import XCTest

@MainActor
class SpringAnimationTests: XCTestCase {
    private let view = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))

    override func tearDown() {
        view.layer.removeAllAnimations()
    }

    private func assertSpring(
        duration: Double,
        dampingRatio: CGFloat,
        velocity: CGFloat,
        stiffness: CGFloat,
        damping: CGFloat
    ) throws {
        UIView.animate(
            withDuration: duration,
            delay: 0,
            usingSpringWithDamping: dampingRatio,
            initialSpringVelocity: velocity,
            options: [],
            animations: { self.view.center.x += 100 }
        )

        let spring = try XCTUnwrap(view.layer.animation(forKey: "position") as? CASpringAnimation)
        XCTAssertEqual(spring.mass, 1)
        XCTAssertEqual(spring.stiffness, stiffness, accuracy: stiffness * 0.005)
        XCTAssertEqual(spring.damping, damping, accuracy: damping * 0.005)
        XCTAssertEqual(spring.initialVelocity, velocity)
    }

    func testFastSpring() throws {
        try assertSpring(duration: 0.3, dampingRatio: 0.94, velocity: 0.7, stiffness: 783.7, damping: 52.63)
    }

    func testSlowSpring() throws {
        try assertSpring(duration: 1.25, dampingRatio: 0.94, velocity: 0.7, stiffness: 44.09, damping: 12.48)
    }

    func testBouncySpring() throws {
        try assertSpring(duration: 0.65, dampingRatio: 0.39, velocity: 1, stiffness: 547.7, damping: 18.25)
    }

    func testNearlyCriticallyDampedSpring() throws {
        try assertSpring(duration: 1, dampingRatio: 0.97, velocity: 0.7, stiffness: 71.50, damping: 16.40)
    }

    func testSpringWithHighVelocity() throws {
        try assertSpring(duration: 1, dampingRatio: 0.5, velocity: 3, stiffness: 33.82, damping: 5.816)
    }

    func testCriticallyDampedSpring() throws {
        try assertSpring(duration: 1, dampingRatio: 1, velocity: 0, stiffness: 85.26, damping: 18.47)
    }
}
