//
//  CASpringAnimation.swift
//  UIKit
//
//  Created by Michael Knoch on 08.08.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

public class CASpringAnimation: CABasicAnimation {
    public var mass: CGFloat = 1
    public var stiffness: CGFloat = 100
    public var damping: CGFloat = 10
    public var initialVelocity: CGFloat = 0

    init(from animation: CASpringAnimation) {
        mass = animation.mass
        stiffness = animation.stiffness
        damping = animation.damping
        initialVelocity = animation.initialVelocity

        super.init(from: animation)
    }

    override func copy() -> CABasicAnimation {
        return CASpringAnimation(from: self)
    }

    init(prototype: CASpringAnimationPrototype,
         keyPath: AnimationKeyPath,
         fromValue: AnimatableProperty
    ) {
        // Fitted to iOS, UIKit doesn't document how it derives the stiffness
        let dampingRatio = min(max(prototype.damping, 0.01), 1)
        let naturalFrequency = if dampingRatio < 1 {
            (4.63 / dampingRatio + 3.46) / prototype.duration
        } else {
            9.2334 / prototype.duration
        }

        stiffness = naturalFrequency * naturalFrequency
        damping = 2 * dampingRatio * naturalFrequency
        initialVelocity = prototype.initialSpringVelocity

        super.init(
            prototype: prototype,
            keyPath: keyPath,
            fromValue: fromValue,
            timingFunction: .timingFunction(from: prototype.animationGroup.options)
        )
    }

    /// UIKit ends the spring at `duration`, settled or not.
    override func progress(atTimeFraction timeFraction: CGFloat) -> CGFloat {
        guard timeFraction < 1 else {
            return 1
        }

        let time = timeFraction * duration
        let naturalFrequency = (stiffness / mass).squareRoot()
        let dampingRatio = damping / (2 * (stiffness * mass).squareRoot())
        let decay = exp(-dampingRatio * naturalFrequency * time)

        let distanceToTarget = if dampingRatio < 1 {
            underdampedDistance(time: time, naturalFrequency: naturalFrequency, dampingRatio: dampingRatio)
        } else {
            1 + (naturalFrequency - initialVelocity) * time
        }

        return 1 - decay * distanceToTarget
    }

    private func underdampedDistance(time: CGFloat, naturalFrequency: CGFloat, dampingRatio: CGFloat) -> CGFloat {
        let dampedFrequency = naturalFrequency * (1 - dampingRatio * dampingRatio).squareRoot()
        let sineAmplitude = (dampingRatio * naturalFrequency - initialVelocity) / dampedFrequency
        return cos(dampedFrequency * time) + sineAmplitude * sin(dampedFrequency * time)
    }
}
