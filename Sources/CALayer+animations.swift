//
//  CALayer+animations.swift
//  UIKit
//
//  Created by Michael Knoch on 31.07.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

extension CALayer {
    public func add(_ animation: CABasicAnimation, forKey keyPath: String) {
        if let group = animation as? CAAnimationGroup {
            for (index, groupedAnimation) in group.groupedAnimations().enumerated() {
                add(groupedAnimation, forKey: "\(keyPath).\(index)")
            }
            return
        }

        let copy = animation.copy()
        copy.creationTime = Timer()

        // animation.fromValue is optional, set it to currently visible state if nil
        if copy.fromValue == nil, let keyPath = copy.keyPath {
            copy.fromValue = (_presentation ?? self).value(forKeyPath: keyPath)
        }

        copy.animationGroup?.queuedAnimations += 1

        animations[keyPath]?.animationGroup?.animationDidStop(finished: false)
        animations[keyPath] = copy
    }

    public func animation(forKey key: String) -> CABasicAnimation? {
        return animations[key]
    }

    public func removeAnimation(forKey key: String) {
        animations.removeValue(forKey: key)

        let groupedAnimationPrefix = key + "."
        for groupedAnimationKey in animations.keys where groupedAnimationKey.hasPrefix(groupedAnimationPrefix) {
            animations.removeValue(forKey: groupedAnimationKey)
        }
    }

    public func removeAllAnimations() {
        animations.removeAll()
    }

    func onWillSet(keyPath: AnimationKeyPath) {
        CALayer.layerTreeIsDirty = true
        let animationKey = keyPath.rawValue
        if let animation = action(forKey: animationKey) as? CABasicAnimation,
            self.hasBeenRenderedInThisPartOfOverallLayerHierarchy
                || animation.wasCreatedInUIAnimateBlock,
            !self.isPresentationForAnotherLayer,
            !CATransaction.disableActions()
        {
            add(animation, forKey: animationKey)
        }
    }

    func onDidSetAnimations(wasEmpty: Bool) {
        if !animations.isEmpty && wasEmpty {
            UIView.layersWithAnimations.insert(self)
            _presentation = createPresentation()

        } else if animations.isEmpty && !wasEmpty {
            _presentation = nil
            UIView.layersWithAnimations.remove(self)
        }
    }
}

extension CALayer {
    func animate(at currentTime: Timer) {
        let presentation = createPresentation()

        animations.forEach { (key, animation) in
            let animationProgress = animation.progress(for: currentTime)
            update(presentation, for: animation, with: animationProgress)

            if animationProgress == 1 && animation.isRemovedOnCompletion {
                removeAnimation(forKey: key)
                animation.animationGroup?.animationDidStop(finished: true)
            }
        }

        self._presentation = animations.isEmpty ? nil : presentation
    }

    private func update(_ presentation: CALayer, for animation: CABasicAnimation, with progress: CGFloat) {
        guard let keyPath = animation.keyPath else { return }

        switch keyPath {
        case .backgroundColor:
            guard let start = animation.fromValue as? UIColor else { return }
            let end = animation.toValue as? UIColor ?? self.backgroundColor ?? UIColor.clear
            presentation.backgroundColor = start.interpolation(to: end, progress: progress)

        case .position:
            guard let start = animation.fromValue as? CGPoint else { return }
            let end = animation.toValue as? CGPoint ?? self.position
            presentation.position = start + (end - start) * progress

        case .anchorPoint:
            guard let start = animation.fromValue as? CGPoint else { return }
            let end = animation.toValue as? CGPoint ?? self.anchorPoint
            presentation.anchorPoint = start + (end - start) * progress

        case .bounds:
            guard let startBounds = animation.fromValue as? CGRect else { return }
            let endBounds = animation.toValue as? CGRect ?? self.bounds
            presentation.bounds = (startBounds + (endBounds - startBounds) * progress)

        case .opacity:
            guard let startOpacity = animation.fromValue as? Float else { return }
            let endOpacity = animation.toValue as? Float ?? self.opacity
            let opacity = startOpacity + ((endOpacity - startOpacity)) * Float(progress)
            presentation.opacity = min(max(opacity, 0), 1)

        case .cornerRadius:
            guard let cornerRadius = numericValue(for: animation, at: progress) else { return }
            presentation.cornerRadius = cornerRadius

        case .transform:
            guard let startTransform = animation.fromValue as? CATransform3D else { return }
            let endTransform = animation.toValue as? CATransform3D ?? self.transform
            let interpolatedTransform = interpolate(
                startTransform: startTransform,
                endTransform: endTransform,
                progress: Float(progress)
            )
            presentation.transform = interpolatedTransform

        case .transformScale, .transformScaleX:
            guard let scale = numericValue(for: animation, at: progress) else { return }
            let scaleY = keyPath == .transformScaleX ? 1 : scale
            presentation.transform = presentation.transform.concat(
                CATransform3DMakeScale(scale, scaleY, 1)
            )

        case .unknown: break
        }
    }

    private func numericValue(for animation: CABasicAnimation, at progress: CGFloat) -> CGFloat? {
        if let keyframeAnimation = animation as? CAKeyframeAnimation {
            return keyframeAnimation.value(at: progress)
        }

        guard let keyPath = animation.keyPath, let start = animation.fromValue as? CGFloat else {
            return nil
        }
        let end = animation.toValue as? CGFloat ?? value(forKeyPath: keyPath) as? CGFloat ?? start
        return start + (end - start) * progress
    }
}

extension CALayer {
    nonisolated static let defaultAnimationDuration: CGFloat = 0.25

    static func defaultAction(forKey event: String) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: AnimationKeyPath(stringLiteral: event))
        animation.duration = CATransaction.animationDuration()
        if let timingFunction = CATransaction.animationTimingFunction() {
            animation.timingFunction = timingFunction
        }
        return animation
    }
}

extension CALayer {
    func value(forKeyPath: AnimationKeyPath) -> AnimatableProperty? {
        switch forKeyPath as AnimationKeyPath  {
        case .backgroundColor: return backgroundColor
        case .opacity: return opacity
        case .bounds: return bounds
        case .transform: return transform
        case .transformScale, .transformScaleX: return CGFloat(transform.m11)
        case .position: return position
        case .anchorPoint: return anchorPoint
        case .cornerRadius: return cornerRadius
        case .unknown: return nil
        }
    }
}

private extension CABasicAnimation {
    var wasCreatedInUIAnimateBlock: Bool {
        return animationGroup != nil
    }
}
