//
//  TransformTests.swift
//  UIKitTests
//
//  Created by Geordie Jay on 12.02.18.
//  Copyright © 2018 flowkey. All rights reserved.
//

import XCTest
@testable import UIKit

class TransformTests: XCTestCase {
    func testTransformVectorMultiply() {
        let scaleX = CGFloat(arc4random_uniform(100))
        let scaleY = CGFloat(arc4random_uniform(100))
        let scaleZ = CGFloat(arc4random_uniform(100))

        let scale = UIKit.CATransform3DMakeScale(scaleX, scaleY, scaleZ)
        let translation = UIKit.CATransform3DMakeTranslation(10.0, 10.0, 10.0)
        let transform = translation * scale // translation applied first, so translation is absolute / unscaled
        let scaledVector = transform.transformingVector(x: 1.0, y: 1.0, z: 1.0) // so post-scale value == scale

        XCTAssertEqual(scaledVector.x, scaleX + 10.0)
        XCTAssertEqual(scaledVector.y, scaleY + 10.0)
        XCTAssertEqual(scaledVector.z, scaleZ + 10.0)
    }

    func testUIKitGPUMatrixPerformance() {
        let translation = UIKit.CATransform3DMakeTranslation(20, 20, 20)
        let scale = UIKit.CATransform3DMakeScale(20, 20, 20)

        let matrixA = translation.concat(scale)
        let matrixB = scale.concat(translation)

        let expectedResult = UIKit.CATransform3D(m11: 400, m12: 0, m13: 0, m14: 0, m21: 0, m22: 400, m23: 0, m24: 0, m31: 0, m32: 0, m33: 400, m34: 0, m41: 8020, m42: 8020, m43: 8020, m44: 1)
        measure {
            for _ in 0 ..< 1000 {
                let result = matrixA.concat(matrixB)
                XCTAssertEqual(result, expectedResult)
            }
        }
    }

    func testScaledByScalesBeforeTheTransform() {
        let transform = UIKit.CGAffineTransform(translationX: 10, y: 0).scaledBy(x: 2, y: 2)

        XCTAssertEqual(UIKit.CGPoint(x: 1, y: 1).applying(transform), UIKit.CGPoint(x: 12, y: 2))
    }

    func testTranslatedByTranslatesBeforeTheTransform() {
        let transform = UIKit.CGAffineTransform(scaleX: 2, y: 2).translatedBy(x: 10, y: 0)

        XCTAssertEqual(UIKit.CGPoint(x: 1, y: 1).applying(transform), UIKit.CGPoint(x: 22, y: 2))
    }
}
