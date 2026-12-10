import Testing
@testable import UIKit

@MainActor
struct UIViewBringSubviewToFrontTests {
    private final class MoveCountingView: UIView {
        var didMoveToSuperviewCount = 0

        override func didMoveToSuperview() {
            didMoveToSuperviewCount += 1
        }
    }

    @Test func viewBecomesLastSubview() {
        let superview = UIView()
        let view = UIView()
        let sibling = UIView()
        superview.addSubview(view)
        superview.addSubview(sibling)

        superview.bringSubviewToFront(view)

        #expect(superview.subviews == [sibling, view])
    }

    @Test func viewIsDrawnAboveLaterSublayers() {
        let superview = UIView()
        let view = UIView()
        superview.addSubview(view)
        superview.layer.addSublayer(CALayer())

        superview.bringSubviewToFront(view)

        #expect(superview.layer.sublayers?.last === view.layer)
    }

    @Test func viewKeepsSuperviewWithoutMoveCallbacks() {
        let superview = UIView()
        let view = MoveCountingView()
        superview.addSubview(view)
        superview.addSubview(UIView())

        superview.bringSubviewToFront(view)

        #expect(view.didMoveToSuperviewCount == 1)
        #expect(view.superview === superview)
    }

    @Test func viewOfOtherSuperviewStaysPut() {
        let superview = UIView()
        let otherSuperview = UIView()
        let view = UIView()
        otherSuperview.addSubview(view)

        superview.bringSubviewToFront(view)

        #expect(superview.subviews.isEmpty)
        #expect(view.superview === otherSuperview)
    }
}
