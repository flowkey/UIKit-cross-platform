//
//  CATransaction.swift
//  UIKit
//
//  Created by Geordie Jay on 25.05.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

import Synchronization

public struct CATransaction {
    // These properties have an underscore suffix to avoid conflicts between instance and static members:
    private var disableActions_ = false
    private var animationDuration_: CGFloat = CALayer.defaultAnimationDuration
    private var animationTimingFunctionName_: CAMediaTimingFunctionName?

    private static let transactionStack = Mutex<[CATransaction]>([])

    public static func begin() {
        transactionStack.withLock { $0.append(CATransaction()) }
    }

    public static func commit() {
        transactionStack.withLock { _ = $0.removeLast() }
    }

    public static func disableActions() -> Bool {
        return transactionStack.withLock { $0.last?.disableActions_ ?? false }
    }

    public static func setDisableActions(_ newValue: Bool) {
        transactionStack.withLock { transactionStack in
            if transactionStack.isEmpty { return }
            transactionStack[transactionStack.count - 1].disableActions_ = newValue
        }
    }

    public static func animationDuration() -> CGFloat {
        return transactionStack.withLock { $0.last?.animationDuration_ ?? CALayer.defaultAnimationDuration }
    }

    public static func setAnimationDuration(_ newValue: CGFloat) {
        transactionStack.withLock { transactionStack in
            if transactionStack.isEmpty { return }
            transactionStack[transactionStack.count - 1].animationDuration_ = newValue
        }
    }

    public static func animationTimingFunction() -> CAMediaTimingFunction? {
        let name = transactionStack.withLock { $0.last?.animationTimingFunctionName_ }
        return name.map(CAMediaTimingFunction.init(name:))
    }

    public static func setAnimationTimingFunction(_ newValue: CAMediaTimingFunction?) {
        transactionStack.withLock { transactionStack in
            if transactionStack.isEmpty { return }
            transactionStack[transactionStack.count - 1].animationTimingFunctionName_ = newValue?.name
        }
    }
}
    
