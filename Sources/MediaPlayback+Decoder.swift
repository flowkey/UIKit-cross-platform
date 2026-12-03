#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    final class Decoder {
        let codec: OpaquePointer
        var inputEnded = false
        var outputEnded = false
        /// A dequeued output buffer waiting for its presentation time.
        var pendingOutput: (index: Int, microseconds: Int64)?
        /// Microseconds after the last output, for deciding whether a seek can decode forward.
        var decodedUpTo: Int64 = 0

        init?(format: OpaquePointer, window: OpaquePointer?) {
            var mime: UnsafePointer<CChar>?
            guard
                AMediaFormat_getString(format, AMEDIAFORMAT_KEY_MIME, &mime),
                let mime,
                let codec = AMediaCodec_createDecoderByType(mime)
            else {
                return nil
            }

            guard
                AMediaCodec_configure(codec, format, window, nil, 0) == AMEDIA_OK,
                AMediaCodec_start(codec) == AMEDIA_OK
            else {
                AMediaCodec_delete(codec)
                return nil
            }

            self.codec = codec
        }

        func flush() {
            pendingOutput = nil
            _ = AMediaCodec_flush(codec)
            inputEnded = false
            outputEnded = false
        }

        deinit {
            _ = AMediaCodec_stop(codec)
            AMediaCodec_delete(codec)
        }

        /// Queues the first of `packets` when the codec has room.
        ///
        /// Returns the bytes it took, or nil when it took none.
        func feed(from packets: inout [Packet]) -> Int? {
            if inputEnded {
                return nil
            }

            guard let packet = packets.first else {
                return nil
            }

            let index = AMediaCodec_dequeueInputBuffer(codec, 0)
            guard index >= 0 else {
                return nil
            }

            var capacity = 0
            guard let buffer = AMediaCodec_getInputBuffer(codec, Int(index), &capacity) else {
                return nil
            }

            let byteCount = min(packet.bytes.count, capacity)
            packet.bytes.withUnsafeBytes {
                buffer.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: byteCount)
            }

            let flags = packet.isEnd ? UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) : 0
            let presentationTime = UInt64(max(packet.microseconds, 0))
            _ = AMediaCodec_queueInputBuffer(codec, Int(index), 0, byteCount, presentationTime, flags)

            inputEnded = packet.isEnd
            packets.removeFirst()
            return packet.bytes.count
        }
    }

    struct AudioState {
        var channelCount = 2
        var sampleRate = 44100
        var isFloat = false
        var stretch: TimeStretch?
        /// Stretched stereo samples the ring had no room for yet.
        var pending: [Float] = []
        /// Decoded audio before this time is dropped, after a seek.
        var trimBefore: Int64?
        /// Where the next audio written starts, for an output made later.
        var segmentStart: Int64 = 0
    }
}
#endif
