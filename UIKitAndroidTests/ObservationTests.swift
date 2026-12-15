#if os(Android)
import Dispatch
import Synchronization
import Testing
@testable import UIKit

struct ObservationTests {
    /// Foundation's observations can be invalidated from any thread, and the work of ending one runs once.
    @Test func invalidatingOnSeveralThreadsEndsTheObservationOnce() {
        let counter = InvalidationCounter()
        for _ in 0 ..< 2000 {
            let observation = NSKeyValueObservation(onInvalidate: { counter.count.add(1, ordering: .relaxed) })
            DispatchQueue.concurrentPerform(iterations: 4, execute: { _ in
                observation.invalidate()
                #expect(!observation.isValid)
            })
        }

        #expect(counter.count.load(ordering: .relaxed) == 2000)
    }

    @MainActor
    @Test func anItemReportsItsVideosSize() async throws {
        let item = AVPlayerItem(asset: AVAsset())
        var reportedSizes: [CGSize] = []
        let observation = item.observe(\.presentationSize, changeHandler: { item, _ in
            reportedSizes.append(item.presentationSize)
        })

        let playback = MediaPlayback(source: try testMediaSource(named: "video.mp4", onRelease: {}))
        let player = AVPlayer(playerItem: item, playback: playback)

        #expect(await wait(seconds: 10, until: { item.presentationSize != .zero }))
        #expect(item.presentationSize == CGSize(width: 320, height: 240))
        #expect(reportedSizes == [CGSize(width: 320, height: 240)])
        withExtendedLifetime((observation, player)) {}
    }

    /// An observation released off the main thread stops reporting at once, before its entry is removed.
    @MainActor
    @Test func anObservationReleasedOnAnotherThreadReportsNothing() {
        let item = AVPlayerItem(asset: AVAsset())
        var reportCount = 0
        let holder = ObservationHolder()
        holder.observation.withLock { $0 = item.observe(\.presentationSize, changeHandler: { _, _ in reportCount += 1 }) }

        // The main actor stays blocked, so the entry is still there when the size changes.
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.global().async(execute: {
            holder.observation.withLock { $0 = nil }
            released.signal()
        })

        released.wait()
        item.presentationSize = CGSize(width: 1, height: 1)
        #expect(reportCount == 0)
    }

    /// Only `presentationSize` is observable, so another `CGSize` property doesn't report its changes instead.
    @MainActor
    @Test func anotherSizeIsNotObservedAsThePresentationSize() {
        let item = AVPlayerItem(asset: AVAsset())
        var reportCount = 0
        let observation = item.observe(\.otherSize, changeHandler: { _, _ in reportCount += 1 })

        item.presentationSize = CGSize(width: 1, height: 1)
        #expect(reportCount == 0)
        withExtendedLifetime(observation) {}
    }
}

extension AVPlayerItem {
    fileprivate var otherSize: CGSize { .zero }
}

private final class ObservationHolder: Sendable {
    let observation = Mutex<NSKeyValueObservation?>(nil)
}

private final class InvalidationCounter: Sendable {
    let count = Atomic(0)
}
#endif
