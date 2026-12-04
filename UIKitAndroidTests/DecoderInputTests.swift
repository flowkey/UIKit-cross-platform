#if os(Android)
import Android
import CAndroidMedia
import Testing
@testable import UIKit

struct DecoderInputTests {
    /// A sample cut to the codec's input buffer would decode as a corrupt frame, so it fails the player.
    @Test func aPacketLargerThanTheInputBufferFails() throws {
        let format = try #require(AMediaFormat_new())
        defer { AMediaFormat_delete(format) }

        AMediaFormat_setString(format, AMEDIAFORMAT_KEY_MIME, "audio/raw")
        AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_SAMPLE_RATE, 44100)
        AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_CHANNEL_COUNT, 2)

        let decoder = try #require(MediaPlayback.Decoder(format: format, window: nil))
        let bytes = [UInt8](repeating: 0, count: 8 << 20)
        let packet = MediaPlayback.Packet(bytes: bytes, microseconds: 0, isEnd: false, isSync: true)
        var packets = [packet]

        // The codec may have no input buffer free right after it starts.
        var outcome: Result<Int?, MediaPlayback.Failure> = .success(nil)
        for _ in 0 ..< 200 {
            outcome = Result { () throws(MediaPlayback.Failure) in try decoder.feed(from: &packets) }
            if outcome != .success(nil) {
                break
            }

            usleep(10_000)
        }

        #expect(outcome == .failure(.decoderInputTooLarge))
    }
}
#endif
