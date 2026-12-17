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

    public override init(keyPath: AnimationKeyPath) {
        super.init(keyPath: keyPath)
    }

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
        let dampingRatio = min(max(prototype.damping, CGFloat(Float.ulpOfOne)), 1)
        let naturalFrequency = CASpringAnimation.naturalFrequency(
            settlingAt: prototype.duration,
            dampingRatio: dampingRatio,
            initialVelocity: prototype.initialSpringVelocity
        )

        stiffness = naturalFrequency * naturalFrequency
        damping = 2 * dampingRatio * naturalFrequency
        initialVelocity = prototype.initialSpringVelocity

        super.init(
            prototype: prototype,
            keyPath: keyPath,
            fromValue: fromValue,
            timingFunction: nil
        )
    }

    /// Solves the settling condition iOS uses with Newton's method from the same start, measured on the simulator.
    private static func naturalFrequency(
        settlingAt duration: CGFloat,
        dampingRatio: CGFloat,
        initialVelocity: CGFloat
    ) -> CGFloat {
        let settlingThreshold: CGFloat = 0.001
        let initialVelocityTimesDuration = initialVelocity * duration
        var naturalFrequencyTimesDuration: CGFloat = 5

        for _ in 0..<100 {
            let decay = exp(-dampingRatio * naturalFrequencyTimesDuration)
            let amplitude: CGFloat
            let amplitudeSlope: CGFloat
            if dampingRatio < 1 {
                let dampedFrequencyRatio = (1 - dampingRatio * dampingRatio).squareRoot()
                amplitude = (dampingRatio - initialVelocityTimesDuration / naturalFrequencyTimesDuration) / dampedFrequencyRatio
                amplitudeSlope = initialVelocityTimesDuration
                    / (naturalFrequencyTimesDuration * naturalFrequencyTimesDuration * dampedFrequencyRatio)
            } else {
                amplitude = 1 + naturalFrequencyTimesDuration - initialVelocityTimesDuration
                amplitudeSlope = 1
            }

            let residual = abs(amplitude) * decay - settlingThreshold
            let slope = (amplitude < 0 ? -1 : 1) * (amplitudeSlope - dampingRatio * amplitude) * decay
            guard slope != 0 else { break }

            let step = residual / slope
            naturalFrequencyTimesDuration = abs(naturalFrequencyTimesDuration - step)
            guard abs(step) > 1e-12 * naturalFrequencyTimesDuration else { break }
        }

        return naturalFrequencyTimesDuration / duration
    }

    /// UIKit ends the spring at `duration`, settled or not.
    override func progress(atTimeFraction timeFraction: CGFloat) -> CGFloat {
        guard timeFraction < 1 else {
            return 1
        }

        let time = timeFraction * duration
        let naturalFrequency = (stiffness / mass).squareRoot()
        let dampingRatio = damping / (2 * (stiffness * mass).squareRoot())
        let decayRate = dampingRatio * naturalFrequency

        let remainingDistance: CGFloat
        if dampingRatio < 1 {
            let dampedFrequency = naturalFrequency * (1 - dampingRatio * dampingRatio).squareRoot()
            let sineAmplitude = (decayRate - initialVelocity) / dampedFrequency
            remainingDistance = exp(-decayRate * time)
                * (cos(dampedFrequency * time) + sineAmplitude * sin(dampedFrequency * time))
        } else if dampingRatio == 1 {
            remainingDistance = exp(-decayRate * time) * (1 + (naturalFrequency - initialVelocity) * time)
        } else {
            let dampedFrequency = naturalFrequency * (dampingRatio * dampingRatio - 1).squareRoot()
            let sinhAmplitude = (decayRate - initialVelocity) / dampedFrequency
            remainingDistance = (
                (1 + sinhAmplitude) * exp((dampedFrequency - decayRate) * time)
                    + (1 - sinhAmplitude) * exp(-(dampedFrequency + decayRate) * time)
            ) / 2
        }

        return 1 - remainingDistance
    }
}
