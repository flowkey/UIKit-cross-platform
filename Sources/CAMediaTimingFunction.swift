//
//  CAMediaTimingFunction.swift
//  UIKit
//
//  Created by Michael Knoch on 22.08.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

public let kCAMediaTimingFunctionLinear = "linear"
public let kCAMediaTimingFunctionEaseIn = "easeIn"
public let kCAMediaTimingFunctionEaseOut = "easeOut"
public let kCAMediaTimingFunctionEaseInEaseOut = "easeInEaseOut"
public let kCAMediaTimingFunctionDefault = "default"
let kCAMediaTimingFunctionCustomEaseOut = "customEaseOut"

public struct CAMediaTimingFunctionName: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let linear = CAMediaTimingFunctionName(rawValue: kCAMediaTimingFunctionLinear)
    public static let easeIn = CAMediaTimingFunctionName(rawValue: kCAMediaTimingFunctionEaseIn)
    public static let easeOut = CAMediaTimingFunctionName(rawValue: kCAMediaTimingFunctionEaseOut)
    public static let easeInEaseOut = CAMediaTimingFunctionName(rawValue: kCAMediaTimingFunctionEaseInEaseOut)
    public static let `default` = CAMediaTimingFunctionName(rawValue: kCAMediaTimingFunctionDefault)
}

public class CAMediaTimingFunction {
    let name: CAMediaTimingFunctionName
    private let timing: (CGFloat) -> CGFloat

    public convenience init(name: CAMediaTimingFunctionName) {
        self.init(name: name.rawValue)
    }

    init(name: String) {
        self.name = CAMediaTimingFunctionName(rawValue: name)
        switch name {
        case kCAMediaTimingFunctionDefault:
            timing = CAMediaTimingFunction.easeOutCubic
        case kCAMediaTimingFunctionLinear:
            timing = CAMediaTimingFunction.linear
        case kCAMediaTimingFunctionEaseIn:
            timing = CAMediaTimingFunction.easeInCubic
        case kCAMediaTimingFunctionEaseOut:
            timing = CAMediaTimingFunction.easeOutQuad
        case kCAMediaTimingFunctionCustomEaseOut:
            timing = CAMediaTimingFunction.customEaseOut
        case kCAMediaTimingFunctionEaseInEaseOut:
            timing = CAMediaTimingFunction.easeInOutCubic
        default: fatalError("invalid name in CAMediaTimingFunction init")
        }
    }

    subscript(at x: CGFloat) -> CGFloat {
        return timing(x)
    }
}

extension CAMediaTimingFunction {
    static func linear(_ x: CGFloat) -> CGFloat { return x }
    static func easeInCubic(_ x: CGFloat) -> CGFloat { return x * x * x }
    static func easeOutCubic(_ x: CGFloat) -> CGFloat { 
        let t = x - 1
        return ((t * t * t) + 1)
    }
    static func easeInQuad(_ x: CGFloat) -> CGFloat { return x * x }
    static func easeOutQuad(_ x: CGFloat) -> CGFloat { return x * (2 - x) }
    static func easeInOutCubic(_ x: CGFloat) -> CGFloat {
        return x < 0.5 ? 2 * (x * x) : -1 + (4 - 2 * x) * x
    }

    // from CubicBezier1D optimising away constant terms
    static func customEaseOut(_ x: CGFloat) -> CGFloat {
        let term1 = UIScrollViewDecelerationRateNormal * 3 * x * (1 - x) * (1 - x)
        let term2 = 3 * (x * x) * (1 - x)
        let term3 = x * x * x

        return term1 + term2 + term3
    }
}
