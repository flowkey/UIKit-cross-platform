#if os(Android)
import Testing
@testable import UIKit

struct AudioOutputWritingTests {
    /// Stretched audio longer than the ring, as a very low rate makes it, still plays.
    @Test func audioLongerThanTheRingIsWrittenAsTheRingEmpties() throws {
        // The ring holds half a second, 50 frames.
        let output = try #require(AudioOutput(sampleRate: 100, streamCalls: silentStreams))
        let samples = (0 ..< 300).map { Float($0) }
        var pending = samples

        let heard = UnsafeMutablePointer<Float>.allocate(capacity: 100)
        defer { heard.deallocate() }

        var played: [Float] = []
        for _ in 0 ..< 10 {
            _ = output.writeWhatFits(of: &pending)
            output.render(into: heard, frameCount: 50)
            played += UnsafeBufferPointer(start: heard, count: 100)
        }

        #expect(pending.isEmpty)
        #expect(Array(played.prefix(samples.count)) == samples)
    }
}

/// Streams that play nothing, for tests of the ring alone.
let silentStreams = AudioStreamCalls(
    open: { _ in OpaquePointer(bitPattern: 1) },
    close: { _ in },
    requestStart: { _ in },
    requestPause: { _ in },
    timestamp: { _ in nil }
)
#endif
