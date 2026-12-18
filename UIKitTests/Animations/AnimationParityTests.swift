//
//  AnimationParityTests.swift
//  UIKitTests
//
//  Runs against iOS's UIKit and ours.
//

import XCTest

@MainActor
class AnimationParityTests: XCTestCase {
    func testViewCreatedInAnimationKeepsItsInitialFrame() {
        var view = UIView()
        UIView.animate(withDuration: 1, delay: 0, options: [], animations: {
            view = UIView(frame: CGRect(x: 10, y: 10, width: 50, height: 50))
        })

        XCTAssertNil(view.layer.animation(forKey: "position"))
        XCTAssertNil(view.layer.animation(forKey: "bounds"))
    }

    func testCornerRadiusAnimates() {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        UIView.animate(withDuration: 1, delay: 0, options: [], animations: {
            view.layer.cornerRadius = 10
        })

        XCTAssertNotNil(view.layer.animation(forKey: "cornerRadius"))
    }
}
