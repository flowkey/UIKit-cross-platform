extension UIView {
    static var layersWithAnimations = Set<CALayer>()
    static var currentAnimationPrototype: CABasicAnimationPrototype?
    /// Completions of `animate` calls that queued no animation.
    ///
    /// They wait for the next frame, because a completion that calls `animate` again would otherwise recurse.
    static var completionsForNextFrame: [(Bool) -> Void] = []

    public static func animate(
        withDuration duration: Double,
        delay: Double = 0.0,
        options: UIView.AnimationOptions = [],
        animations: () -> Void,
        completion: ((Bool) -> Void)? = nil
    ) {
        let outerAnimationPrototype = currentAnimationPrototype
        currentAnimationPrototype = CABasicAnimationPrototype(
            duration: CGFloat(duration),
            delay: CGFloat(delay),
            animationGroup: .init(options: options, completion: completion)
        )

        animations()

        if currentAnimationPrototype?.animationGroup.queuedAnimations == 0, let completion {
            completionsForNextFrame.append(completion)
        }
        currentAnimationPrototype = outerAnimationPrototype
    }

    public static func animate(withDuration duration: Double, _ animations: () -> Void) {
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [],
            animations: animations
        )
    }

    public static func animate(
        withDuration duration: Double,
        delay: Double,
        usingSpringWithDamping: CGFloat,
        initialSpringVelocity: CGFloat,
        options: UIView.AnimationOptions = [],
        animations: () -> Void,
        completion: ((Bool) -> Void)? = nil
    ) {
        let outerAnimationPrototype = currentAnimationPrototype
        currentAnimationPrototype = CASpringAnimationPrototype(
            duration: CGFloat(duration),
            delay: CGFloat(delay),
            damping: usingSpringWithDamping,
            initialSpringVelocity: initialSpringVelocity,
            animationGroup: .init(options: options, completion: completion)
        )

        animations()

        if currentAnimationPrototype?.animationGroup.queuedAnimations == 0, let completion {
            completionsForNextFrame.append(completion)
        }
        currentAnimationPrototype = outerAnimationPrototype
    }

    public static func performWithoutAnimation(_ actionsWithoutAnimation: () -> Void) {
        let outerAnimationPrototype = currentAnimationPrototype
        currentAnimationPrototype = nil
        actionsWithoutAnimation()
        currentAnimationPrototype = outerAnimationPrototype
    }

    static func animateIfNeeded(at currentTime: Timer) {
        let completions = completionsForNextFrame
        completionsForNextFrame = []
        for completion in completions { completion(true) }

        layersWithAnimations.forEach { $0.animate(at: currentTime) }
    }

    static func completePendingAnimations() {
        let ARBITRARY_LARGE_NUMBER = 999_999_999 as Double
        animateIfNeeded(at: Timer(startingAt: ARBITRARY_LARGE_NUMBER))
    }
}

public extension UIView {
    struct AnimationOptions: RawRepresentable, OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        public static let allowUserInteraction = AnimationOptions(rawValue: 1 << 0)
        public static let beginFromCurrentState = AnimationOptions(rawValue: 1 << 1)
        public static let curveEaseIn = AnimationOptions(rawValue: 1 << 2)
        public static let curveEaseOut = AnimationOptions(rawValue: 1 << 3)
        public static let curveEaseInOut = AnimationOptions(rawValue: 1 << 4)
        public static let curveLinear = AnimationOptions(rawValue: 1 << 5)
        static let customEaseOut = AnimationOptions(rawValue: 1 << 9)
    }
}
