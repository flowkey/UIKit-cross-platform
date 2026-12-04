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

    /// A restart would decode from the same sync sample, so a target with none on the way decodes on.
    @Test func aTargetWithNoSyncSampleOnTheWayDecodesOn() {
        #expect(decodesOn(to: 2_900_000, from: 100_000, syncSample: nil))
    }

    /// Decoding through seconds of video is work a restart at the sync sample before the target skips.
    @Test func aSyncSampleFarOnTheWayRestarts() {
        #expect(!decodesOn(to: 1_400_000, from: 400_000, syncSample: 1_000_000))
    }

    /// A restart costs more than decoding the few frames up to a sync sample just ahead.
    @Test func aSyncSampleJustAheadDecodesOn() {
        #expect(decodesOn(to: 1_400_000, from: 800_000, syncSample: 1_000_000))
    }

    @Test func aTargetTheDecoderHasPassedRestarts() {
        #expect(!decodesOn(to: 900_000, from: 1_000_000, syncSample: nil))
    }

    @Test func aSyncSampleReadOnTheWayIsFound() {
        let syncSample = syncSampleOnTheWay(
            to: 1_400_000,
            from: 400_000,
            syncSampleRead: 1_000_000,
            knownUpTo: 2_000_000,
            lastSyncSample: 1_000_000,
            syncSampleInterval: 1_000_000
        )

        #expect(syncSample == 1_000_000)
    }

    /// Past what is read, the sync samples are expected at the interval seen so far.
    @Test func aSyncSamplePastWhatIsReadIsExpectedAtTheInterval() {
        let beforeTheNext = syncSampleOnTheWay(
            to: 5_500_000,
            from: 3_200_000,
            syncSampleRead: nil,
            knownUpTo: 3_500_000,
            lastSyncSample: 3_000_000,
            syncSampleInterval: 3_000_000
        )

        let pastTheNext = syncSampleOnTheWay(
            to: 6_500_000,
            from: 3_200_000,
            syncSampleRead: nil,
            knownUpTo: 3_500_000,
            lastSyncSample: 3_000_000,
            syncSampleInterval: 3_000_000
        )

        #expect(beforeTheNext == nil)
        #expect(pastTheNext == 6_000_000)
    }

    /// Before two sync samples are read, the next may come anywhere.
    @Test func aSyncSampleMayComeAnywhereWhileTheIntervalIsUnknown() {
        let syncSample = syncSampleOnTheWay(
            to: 2_000_000,
            from: 1_000_000,
            syncSampleRead: nil,
            knownUpTo: 1_500_000,
            lastSyncSample: 0,
            syncSampleInterval: nil
        )

        #expect(syncSample == 2_000_000)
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
