#if os(Android)
import Testing
@testable import UIKit

struct SyncSampleIntervalTests {
    /// Sync samples a steady distance apart are expected at that distance.
    @Test func evenlySpacedSyncSamplesGiveTheirInterval() {
        #expect(interval(afterSyncSamplesAt: [0, 3_000_000, 6_000_000]) == 3_000_000)
        #expect(interval(afterSyncSamplesAt: [0, 3_000_000, 6_040_000]) == 3_040_000)
    }

    /// Sync samples added at scene cuts lie anywhere, so none is expected at a distance.
    @Test func unevenlySpacedSyncSamplesGiveNoInterval() {
        #expect(interval(afterSyncSamplesAt: [0, 10_000_000, 12_000_000]) == nil)
        #expect(interval(afterSyncSamplesAt: [0, 3_000_000]) == nil)
    }

    private func interval(afterSyncSamplesAt times: [Int64]) -> Int64? {
        var decoding = MediaPlayback.DecodingState(
            durationMicroseconds: 0,
            videoFormat: nil,
            imageReader: nil,
            video: nil,
            audio: nil
        )

        let packets = times.map { MediaPlayback.Packet(bytes: [], microseconds: $0, isEnd: false, isSync: true) }
        decoding.take(videoPackets: packets)
        return decoding.syncSampleInterval
    }
}
#endif
