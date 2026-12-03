import Testing
@testable import UIKit

struct VideoSeekingTests {
    /// A seek forward from the frame on screen shows the frames on the way, so the picture follows a scrub.
    @Test(arguments: [1_040_000, 1_500_000, 1_960_000] as [Int64])
    func aFrameBetweenTheShownFrameAndTheTargetIsShown(frame: Int64) {
        #expect(seekFrameUse(frame: frame, shownFrame: 1_000_000, target: 2_000_000, tolerance: 0) == .showOnTheWay)
    }

    /// A seek back would move the picture away from its target and then toward it again.
    @Test(arguments: [0, 400_000, 960_000] as [Int64])
    func aFrameBeforeATargetBehindTheShownFrameIsDropped(frame: Int64) {
        #expect(seekFrameUse(frame: frame, shownFrame: 2_000_000, target: 1_000_000, tolerance: 0) == .drop)
    }

    @Test func aFrameNotAfterTheShownFrameIsDropped() {
        #expect(seekFrameUse(frame: 1_000_000, shownFrame: 1_000_000, target: 2_000_000, tolerance: 0) == .drop)
        #expect(seekFrameUse(frame: 960_000, shownFrame: 1_000_000, target: 2_000_000, tolerance: 0) == .drop)
    }

    @Test func noFrameIsShownOnTheWayFromAnEmptyScreen() {
        #expect(seekFrameUse(frame: 1_000_000, shownFrame: nil, target: 2_000_000, tolerance: 0) == .drop)
    }

    /// A seek with no tolerance ends with the frame at its target, never one before it.
    @Test func theTargetFrameEndsASeekWithNoTolerance() {
        let target: Int64 = 2_000_000
        #expect(seekFrameUse(frame: 1_960_000, shownFrame: 1_000_000, target: target, tolerance: 0) == .showOnTheWay)
        #expect(seekFrameUse(frame: target, shownFrame: 1_000_000, target: target, tolerance: 0) == .showAndEndSeek)
        #expect(seekFrameUse(frame: target, shownFrame: nil, target: target, tolerance: 0) == .showAndEndSeek)
    }

    @Test func aFrameWithinTheToleranceEndsTheSeek() {
        let use = seekFrameUse(frame: 1_600_000, shownFrame: 3_000_000, target: 2_000_000, tolerance: 500_000)
        #expect(use == .showAndEndSeek)
    }

    /// A scrub moves the target a little at a time, so each step stays within a second of the seek in flight.
    @Test func aStepFromASeekInFlightDecodesOn() {
        #expect(decodesOn(to: 1_600_000, from: 100_000, seekInFlight: 1_500_000))
        #expect(decodesOn(to: 1_400_000, from: 100_000, seekInFlight: 1_500_000))
    }

    @Test func aTargetTheDecoderHasPassedRestarts() {
        #expect(!decodesOn(to: 900_000, from: 1_000_000, seekInFlight: 1_500_000))
    }

    @Test func aTargetMoreThanASecondAheadRestarts() {
        #expect(!decodesOn(to: 2_600_000, from: 100_000, seekInFlight: 1_500_000))
        #expect(!decodesOn(to: 1_200_000, from: 100_000, seekInFlight: nil))
        #expect(decodesOn(to: 1_000_000, from: 100_000, seekInFlight: nil))
    }

    /// A seek in flight that has shown no frame yet is finished first, so a steady scrub keeps showing frames.
    @Test func aRestartWaitsUntilTheSeekInFlightShowsAFrame() {
        #expect(restartWaits(seekInFlightHasShownFrame: false, nanosecondsInFlight: 100_000_000))
        #expect(!restartWaits(seekInFlightHasShownFrame: true, nanosecondsInFlight: 100_000_000))
    }

    @Test func aRestartWaitsAtMostASecond() {
        #expect(restartWaits(seekInFlightHasShownFrame: false, nanosecondsInFlight: 900_000_000))
        #expect(!restartWaits(seekInFlightHasShownFrame: false, nanosecondsInFlight: 1_000_000_000))
    }
}
