import Testing
@testable import UIKit

@MainActor
struct UIViewAnimationChainingTests {
    @Test func animationStartedInCompletionOfSameKeyPathKeepsRunning() {
        let view = UIView()
        view.layer.hasBeenRenderedInThisPartOfOverallLayerHierarchy = true
        defer { UIView.layersWithAnimations = [] }

        UIView.animate(withDuration: 0.1, animations: { view.alpha = 0.5 }, completion: { _ in
            UIView.animate(withDuration: 0.3) { view.alpha = 1 }
        })
        UIView.animateIfNeeded(at: Timer(startingAt: 200))

        #expect(!view.layer.animations.isEmpty)
    }

    @Test func chainedAnimationsWithoutChangesAdvanceOncePerFrame() {
        var completionCount = 0
        UIView.animate(withDuration: 0.1, animations: {}, completion: { _ in
            completionCount += 1
            UIView.animate(
                withDuration: 0.1,
                delay: 0,
                usingSpringWithDamping: 0.5,
                initialSpringVelocity: 0,
                animations: {},
                completion: { _ in completionCount += 1 }
            )
        })

        #expect(completionCount == 0)

        UIView.animateIfNeeded(at: Timer(startingAt: 0))
        #expect(completionCount == 1)

        UIView.animateIfNeeded(at: Timer(startingAt: 0))
        #expect(completionCount == 2)
    }
}
