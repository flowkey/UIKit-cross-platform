//
//  UIScrollView.swift
//  UIKit
//
//  Created by Geordie Jay on 24.05.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

// values from iOS
// Note these are actually acceleration rates (explains why Fast is a smaller value than Normal)
let UIScrollViewDecelerationRateNormal: CGFloat = 0.998
let UIScrollViewDecelerationRateFast: CGFloat = 0.99

@MainActor
open class UIScrollView: UIView {
    open weak var delegate: UIScrollViewDelegate? // TODO: change this to individually settable callbacks
    open var panGestureRecognizer: UIPanGestureRecognizer

    var verticalScrollIndicator = UIView()
    var horizontalScrollIndicator = UIView()

    /// Tells the delegate about every frame of a deceleration, which animates `contentOffset`, as iOS does.
    let decelerationDisplayLink = DisplayLink()

    // TODO: should getBoundsCheckedContentOffset also be applied here or in setContentOffset? check again with iOS
    open var contentOffset: CGPoint {
        get { return bounds.origin }
        set {
            guard newValue != contentOffset else { return }

            // Cancel deceleration animations only when contentOffset gets set without animations.
            // Otherwise we might cancel any "bounds" animations which are not iniated from velocity scrolling.
            if isDecelerating && UIView.currentAnimationPrototype == nil {
                cancelDecelerationAnimations()
            }

            bounds.origin = newValue
            layoutScrollIndicatorsIfNeeded()
        }
    }

    open func setContentOffset(_ point: CGPoint, animated: Bool) {
        precondition(point.x.isFinite)
        precondition(point.y.isFinite)

        contentOffset = point

        // otherwise everything subscribing to scrollViewDidScroll is implicitly animated from velocity scroll
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        delegate?.scrollViewDidScroll(self)
        CATransaction.commit()
    }

    /// The contentOffset that is currently shown on the screen
    /// We won't need this once we implement animations via DisplayLink instead of with UIView.animate
    var visibleContentOffset: CGPoint {
        return (layer._presentation ?? layer).bounds.origin
    }

    /// prevent `newContentOffset` being out of bounds
    func getBoundsCheckedContentOffset(_ newContentOffset: CGPoint) -> CGPoint {
        let minXOffset = -contentInset.left
        let maxXOffset = (contentSize.width + contentInset.right) - bounds.width

        let minYOffset = -contentInset.top
        let maxYOffset = (contentSize.height + contentInset.bottom) - bounds.height

        return CGPoint(
            // avoid unexpected negative offset if content is smaller than available size
            x: contentSize.width <= bounds.width
                ? minXOffset
                : max(minXOffset, min(newContentOffset.x, maxXOffset)),
            y: contentSize.height <= bounds.height
                ? minYOffset
                : max(minYOffset, min(newContentOffset.y, maxYOffset))
        )
    }

    public var indicatorStyle: UIScrollViewIndicatorStyle = .`default` {
        didSet { applyScrollIndicatorsStyle() }
    }

    // TODO: var scrollIndicatorInsets

    var weightedAverageVelocity: CGPoint = .zero

    override public init(frame: CGRect) {
        let panGestureRecognizer = UIScrollViewPanGestureRecognizer()
        self.panGestureRecognizer = panGestureRecognizer
        super.init(frame: frame)
        panGestureRecognizer.scrollView = self
        panGestureRecognizer.onAction = { [weak self] in self?.onPan() }
        decelerationDisplayLink.callback = { [weak self] in
            guard let self else { return }
            self.delegate?.scrollViewDidScroll(self)
        }
        addGestureRecognizer(panGestureRecognizer)
        clipsToBounds = true

        applyScrollIndicatorsStyle()
        [horizontalScrollIndicator, verticalScrollIndicator].forEach {
            $0.alpha = 0
            addSubview($0)
        }
    }

    open var isDecelerating = false {
        didSet {
            decelerationDisplayLink.isPaused = !isDecelerating
            // Hide when we stop decelerating, but only when that wasn't because of a pan
            if !isDecelerating && panGestureRecognizer.state == .possible {
                hideScrollIndicators()
            }
        }
    }

    private func onPan() {
        switch panGestureRecognizer.state {
        case .began:
            // Like iOS, the content doesn't jump by the distance the finger moved before the pan began.
            panGestureRecognizer.setTranslation(.zero, in: self)
            showScrollIndicators()
            delegate?.scrollViewWillBeginDragging(self)
        case .changed:
            scrollByPanTranslation()
        case .ended:
            startDeceleratingIfNecessary()
            weightedAverageVelocity = .zero
        case .cancelled:
            delegate?.scrollViewDidEndDragging(self, willDecelerate: false)
            hideScrollIndicators()
            weightedAverageVelocity = .zero
        case .possible, .failed:
            break
        }
    }

    private func scrollByPanTranslation() {
        let translation = panGestureRecognizer.translation(in: self)
        panGestureRecognizer.setTranslation(.zero, in: self)

        let panGestureVelocity = panGestureRecognizer.velocity(in: self)
        self.weightedAverageVelocity = self.weightedAverageVelocity * 0.2 + panGestureVelocity * 0.8

        let newOffset = getBoundsCheckedContentOffset(visibleContentOffset - translation)
        setContentOffset(newOffset, animated: false)
    }

    open var contentInset: UIEdgeInsets = .zero
    open var contentSize: CGSize = .zero


    // MARK: Scroll Indicators

    let indicatorThickness: CGFloat = 2.5

    private func applyScrollIndicatorsStyle() {
        for scrollIndicator in [verticalScrollIndicator, horizontalScrollIndicator] {
            scrollIndicator.layer.cornerRadius = indicatorThickness / 2
            scrollIndicator.backgroundColor = self.indicatorStyle.backgroundColor
        }
    }

    open var showsVerticalScrollIndicator = true
    open var showsHorizontalScrollIndicator = true

    open func flashScrollIndicators() {
        showScrollIndicators()
        hideScrollIndicators()
    }
}

@MainActor
public protocol UIScrollViewDelegate: AnyObject {
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView)
    func scrollViewDidScroll(_ scrollView: UIScrollView)
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool)
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView)
}

public extension UIScrollViewDelegate {
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {}
    func scrollViewDidScroll(_ scrollView: UIScrollView) {}
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {}
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {}
}

public enum UIScrollViewIndicatorStyle: Sendable {
    case `default`
    case black
    case white

    var backgroundColor: UIColor {
        switch self {
        // Default according to iOS UIKit docs is "black with a white border".
        // But actually it's a black stretchable image with a peak opacity of 0.35.
        // We render it differently, so we add a little opacity to get a similar effect:
        case .`default`: return UIColor.black.withAlphaComponent(0.37)
        case .black: return UIColor.black
        case .white: return UIColor.white
        }
    }
}

/// Like iOS's own scroll view pan, it stops a deceleration as soon as a finger lands.
final class UIScrollViewPanGestureRecognizer: UIPanGestureRecognizer {
    weak var scrollView: UIScrollView?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        scrollView?.cancelDeceleratingIfNeccessary()
    }
}
