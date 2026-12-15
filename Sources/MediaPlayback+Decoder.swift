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
        /// A dequeued output buffer waiting for its presentation time, and where its data starts.
        var pendingOutput: (index: Int, microseconds: Int64, byteOffset: Int)?
        /// Whether the decoder renders its frames to a surface. A video decoder without one has its frames copied.
        let rendersToWindow: Bool
        /// How the video decoder's output buffers hold a picture, once its output format is known.
        var copiedLayout: VideoPlanes.Layout?
        /// Microseconds past which the decoder's output goes on, for deciding whether a seek can decode forward.
        ///
        /// It is the last frame's time, a skipped frame's time plus one, or a restart's target until the first packet.
        var decodedUpTo: Int64 = 0
        /// The latest time of the packets the codec took since it started or was flushed.
        var fedUpTo: Int64 = .min
        /// Whether the codec has taken no input since it was flushed.
        private(set) var isAwaitingInputAfterFlush = false
        /// Whether the codec has given a frame or its output format.
        var hasOutput = false
        /// When the flushed codec, with a packet to take, first had no input buffer for it.
        private var inputWaitStart: Int64?
        /// Whether the codec is treated as stalled, taking no input and giving no output, as tests have it.
        let isStalled: @Sendable () -> Bool

        init?(format: OpaquePointer, window: OpaquePointer?, isStalled: @escaping @Sendable () -> Bool = { false }) {
            self.isStalled = isStalled
            var mime: UnsafePointer<CChar>?
            guard
                AMediaFormat_getString(format, MediaFormatKey.mime, &mime),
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
            rendersToWindow = window != nil
        }

        func flush() {
            pendingOutput = nil
            // A codec flushed before it took anything would only lose the codec-specific data it is yet to take.
            if fedUpTo != .min || hasOutput {
                _ = AMediaCodec_flush(codec)
            }

            inputEnded = false
            outputEnded = false
            isAwaitingInputAfterFlush = true
            inputWaitStart = nil
            fedUpTo = .min
        }

        /// Whether the codec, flushed, has had no input buffer for a waiting packet for 200 ms.
        ///
        /// A flushed codec gets all its input buffers back at once, so a healthy one never waits that long.
        var takesNoInputAfterFlush: Bool {
            guard let inputWaitStart else {
                return false
            }

            return MediaPlayback.nanoseconds().saturatingSubtracting(inputWaitStart) > 200_000_000
        }

        deinit {
            _ = AMediaCodec_stop(codec)
            AMediaCodec_delete(codec)
        }

        /// Queues the first of `packets` when the codec has room.
        ///
        /// Returns the bytes it took, or nil when it took none. A packet larger than the codec's input buffer fails,
        /// since a cut sample decodes as a corrupt frame.
        func feed(from packets: inout [Packet]) throws(Failure) -> Int? {
            if inputEnded {
                return nil
            }

            guard let packet = packets.first else {
                return nil
            }

            let index = isStalled() ? -1 : AMediaCodec_dequeueInputBuffer(codec, 0)
            guard index >= 0 else {
                if isAwaitingInputAfterFlush, inputWaitStart == nil {
                    inputWaitStart = MediaPlayback.nanoseconds()
                }

                return nil
            }

            var capacity = 0
            guard let buffer = AMediaCodec_getInputBuffer(codec, Int(index), &capacity) else {
                return nil
            }

            if packet.bytes.count > capacity {
                throw .decoderInputTooLarge
            }

            let byteCount = packet.bytes.count
            UnsafeMutableRawBufferPointer(start: buffer, count: byteCount).copyBytes(from: packet.bytes)

            let flags = packet.isEnd ? UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) : 0
            let presentationTime = UInt64(max(packet.microseconds, 0))
            _ = AMediaCodec_queueInputBuffer(codec, Int(index), 0, byteCount, presentationTime, flags)

            if isAwaitingInputAfterFlush {
                // Its output starts at this packet, the sync sample the demuxer went back to.
                decodedUpTo = min(decodedUpTo, packet.microseconds)
            }

            isAwaitingInputAfterFlush = false
            inputWaitStart = nil
            fedUpTo = max(fedUpTo, packet.microseconds)

            inputEnded = packet.isEnd
            packets.removeFirst()
            return packet.bytes.count
        }
    }

    /// What the decoding thread keeps from one turn of its loop to the next.
    struct DecodingState {
        /// The longest track's duration, as the file states it.
        let durationMicroseconds: Int64
        let videoFormat: MediaFormat?
        let imageReader: VideoImageReader?
        var video: Decoder?
        var audio: Decoder?

        var audioState = AudioState()
        /// The seek whose frame isn't shown yet.
        var videoSeekTarget: (microseconds: Int64, tolerance: Int64)?
        /// Whether audio waits for the video seek's frame, which it does for at most a second.
        ///
        /// Audio before a seek's target is dropped, so it waits for the video to get there. A seek back to where the
        /// video decoder is yet to go then decodes on, which it couldn't once the audio had passed it. The second keeps
        /// a video track that ends before the audio, or a decoder that shows nothing, from silencing it for good.
        var audioIsHeld: Bool {
            guard videoSeekTarget != nil, let videoSeekStart else {
                return false
            }

            return MediaPlayback.nanoseconds().saturatingSubtracting(videoSeekStart.nanoseconds) < 1_000_000_000
        }

        /// When that seek started, and the frame on screen then.
        var videoSeekStart: (nanoseconds: Int64, shownFrame: Int64?)?
        /// The time of the video frame last rendered into the reader.
        var shownVideoFrame: Int64?
        var isWaiting = false
        var reportedEnd = false

        /// Demuxed packets taken from `shared`, waiting for room in their codec.
        var videoPackets: [Packet] = []
        var audioPackets: [Packet] = []

        /// The last video sync sample demuxed since demuxing last started.
        var lastSyncSample: Int64?
        /// The times between the last three video sync samples demuxed, the latest last.
        var syncSampleGaps: [Int64] = []

        /// The time between video sync samples, while the last two gaps agree to a tenth.
        ///
        /// An encoder that adds sync samples at scene cuts spaces them unevenly, and then none is expected anywhere.
        var syncSampleInterval: Int64? {
            guard syncSampleGaps.count == 2, let last = syncSampleGaps.last, let previous = syncSampleGaps.first else {
                return nil
            }

            return abs(last.saturatingSubtracting(previous)) <= last / 10 ? last : nil
        }

        /// Drops the next video packets while they are frames no other frame refers to, before the seek's target.
        ///
        /// They would only be decoded to be dropped. Returns the bytes dropped.
        mutating func skipDisposableVideoPackets() -> Int {
            guard let video, let target = videoSeekTarget else {
                return 0
            }

            let firstShown = target.microseconds.saturatingSubtracting(target.tolerance)
            var skippedBytes = 0
            while let packet = videoPackets.first, packet.isDisposable, packet.microseconds < firstShown {
                // A seek back to a skipped frame restarts, so the decoder counts as past it.
                video.decodedUpTo = max(video.decodedUpTo, packet.microseconds.saturatingAdding(1))
                skippedBytes += packet.bytes.count
                videoPackets.removeFirst()
            }

            return skippedBytes
        }

        /// Takes `packets` from the demuxer, and notes the sync samples among them.
        mutating func take(videoPackets packets: [Packet]) {
            for packet in packets where packet.isSync {
                if let lastSyncSample, packet.microseconds > lastSyncSample {
                    let gap = packet.microseconds.saturatingSubtracting(lastSyncSample)
                    syncSampleGaps = syncSampleGaps.suffix(1) + [gap]
                }

                lastSyncSample = packet.microseconds
            }

            videoPackets.append(contentsOf: packets)
        }
    }

    struct AudioState {
        var channelCount = 2
        var sampleRate = 44100
        var encoding = PCMEncoding.int16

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
