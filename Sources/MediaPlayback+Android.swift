#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

/// An `AImageReader` the video decoder renders into.
///
/// It is deleted once the decoder and every image taken from it are gone.
final class VideoImageReader: @unchecked Sendable {
    let reader: OpaquePointer
    let window: OpaquePointer

    init?(width: Int, height: Int) {
        // Images the layer holds while the GPU reads them, plus the decoder's own.
        let maxImages: Int32 = 6
        let format = Int32(AIMAGE_FORMAT_PRIVATE.rawValue)
        let usage = UInt64(AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE.rawValue)

        var reader: OpaquePointer?
        guard
            AImageReader_newWithUsage(Int32(width), Int32(height), format, usage, maxImages, &reader) == AMEDIA_OK,
            let reader
        else {
            return nil
        }

        var window: OpaquePointer?
        guard AImageReader_getWindow(reader, &window) == AMEDIA_OK, let window else {
            AImageReader_delete(reader)
            return nil
        }

        self.reader = reader
        self.window = window
    }

    deinit {
        AImageReader_delete(reader)
    }
}

/// Plays one media file.
///
/// A demuxing thread reads samples in file order into queues. It is the only place that waits on the network.
/// A decoding thread feeds the samples to MediaCodec and renders each video frame into a `VideoImageReader` when the
/// clock reaches it. It passes decoded audio through `TimeStretch` into an `AudioOutput`.
/// The clock is the audio being heard, or the monotonic clock in a file without audio.
final class MediaPlayback: @unchecked Sendable {
    /// Called on the main thread when a video frame was rendered.
    var onFrame: (@MainActor () -> Void)?
    /// Called on the main thread when waiting for data starts or stops.
    var onWaitingChange: (@MainActor (Bool) -> Void)?
    /// Called on the main thread when the end is reached.
    var onEnd: (@MainActor () -> Void)?
    var onFailure: (@MainActor () -> Void)?

    private struct Packet {
        var bytes: [UInt8]
        var microseconds: Int64
        var isEnd: Bool
    }

    private struct Shared {
        var isStopped = false
        /// Bumped by every seek that restarts demuxing. Packets of an older one are dropped.
        var generation = 0
        var demuxerSeek: Int64?

        var videoPackets: [Packet] = []
        var audioPackets: [Packet] = []
        var queuedBytes = 0

        var pendingSeek: (target: Int64, tolerance: Int64)?
        var speed: Double = 1
        var speedChanged = false

        var videoFormat: OpaquePointer?
        var audioFormat: OpaquePointer?
        var formatsAreKnown = false
        var imageReader: VideoImageReader?
        var videoColor = VideoColor()
    }

    private struct Clock {
        var isRunning = false
        var speed: Double = 1
        var anchorMicroseconds: Int64 = 0
        var anchorNanoseconds: Int64 = 0
        /// The target of a seek whose frame is not shown yet. It is the time reported meanwhile.
        var seekTarget: Int64?
    }

    private let reader: MediaReader
    private let shared = Mutex(Shared())
    private let clock = Mutex(Clock())

    private let demuxWake = DispatchSemaphore(value: 0)
    private let playbackWake = DispatchSemaphore(value: 0)

    private let audioOutput = Mutex<AudioOutput?>(nil)
    private let volumeBits = Atomic<UInt32>(Float(1).bitPattern)

    private static let maximumQueuedBytes = 8 * 1024 * 1024

    init(reader: MediaReader) {
        self.reader = reader
        DispatchQueue(label: "org.uikit.MediaPlayback.demux").async { [self] in demuxLoop() }
        DispatchQueue(label: "org.uikit.MediaPlayback.decode").async { [self] in decodeLoop() }
    }

    /// Ends both threads. They release the decoders, the stream and the image reader as they finish.
    func stop() {
        shared.withLock { $0.isStopped = true }
        demuxWake.signal()
        playbackWake.signal()
    }

    var imageReader: VideoImageReader? { shared.withLock { $0.imageReader } }

    /// The color signaling of the decoded video.
    ///
    /// The values are those of `AMEDIAFORMAT_KEY_COLOR_RANGE` and `AMEDIAFORMAT_KEY_COLOR_STANDARD`, and nil where
    /// the stream has none.
    struct VideoColor: Equatable, Sendable {
        var range: Int?
        var standard: Int?
    }

    var videoColor: VideoColor { shared.withLock { $0.videoColor } }

    // MARK: Control (any thread)

    func play() {
        clock.withLock { clock in
            if clock.isRunning {
                return
            }

            clock.isRunning = true
            clock.anchorNanoseconds = Self.nanoseconds()
        }

        audioOutput.withLock { $0?.start() }
        playbackWake.signal()
    }

    func pause() {
        let now = currentMicroseconds()
        clock.withLock { clock in
            clock.isRunning = false
            clock.anchorMicroseconds = now
        }

        audioOutput.withLock { $0?.pause() }
        playbackWake.signal()
    }

    var speed: Double {
        get { shared.withLock { $0.speed } }

        set {
            let now = currentMicroseconds()
            clock.withLock { clock in
                clock.anchorMicroseconds = now
                clock.anchorNanoseconds = Self.nanoseconds()
                clock.speed = newValue
            }

            shared.withLock {
                $0.speed = newValue
                $0.speedChanged = true
            }

            playbackWake.signal()
        }
    }

    var volume: Float {
        get { Float(bitPattern: volumeBits.load(ordering: .relaxed)) }

        set {
            volumeBits.store(newValue.bitPattern, ordering: .relaxed)
            audioOutput.withLock { $0?.volume = newValue }
        }
    }

    /// Shows the frame at `microseconds`, or up to `tolerance` before it, and plays on from there.
    func seek(to microseconds: Int64, tolerance: Int64) {
        clock.withLock { clock in
            clock.seekTarget = microseconds
            clock.anchorMicroseconds = microseconds
            clock.anchorNanoseconds = Self.nanoseconds()
        }

        shared.withLock { $0.pendingSeek = (microseconds, tolerance) }
        playbackWake.signal()
    }

    func currentMicroseconds() -> Int64 {
        let state = clock.withLock { $0 }
        if let seekTarget = state.seekTarget {
            return seekTarget
        }

        guard state.isRunning else {
            return state.anchorMicroseconds
        }

        let now = Self.nanoseconds()
        if let output = audioOutput.withLock({ $0 }) {
            return output.presentedMicroseconds(at: now) ?? state.anchorMicroseconds
        }

        let hasAudio = shared.withLock { $0.audioFormat != nil }
        if hasAudio {
            return state.anchorMicroseconds
        }

        let elapsedMicroseconds = Double(now - state.anchorNanoseconds) / 1000
        return state.anchorMicroseconds + Int64(elapsedMicroseconds * state.speed)
    }

    private var isRunning: Bool { clock.withLock { $0.isRunning } }

    static func nanoseconds() -> Int64 {
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        return Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
    }

    private func onMain(_ body: @escaping @MainActor (MediaPlayback) -> Void) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { body(self) }
        }
    }

    // MARK: Demuxing thread

    private func demuxLoop() {
        guard let extractor = MediaExtractor(reader: reader) else {
            shared.withLock { $0.formatsAreKnown = true }
            playbackWake.signal()
            onMain { $0.onFailure?() }
            return
        }

        let videoTrack = extractor.tracks.first { $0.isVideo }
        let audioTrack = extractor.tracks.first { $0.isAudio }
        for track in [videoTrack, audioTrack].compactMap({ $0 }) {
            _ = AMediaExtractor_selectTrack(extractor.extractor, track.index)
        }

        let imageReader = videoTrack.flatMap { makeImageReader(for: $0) }
        shared.withLock {
            $0.videoFormat = imageReader == nil ? nil : videoTrack?.format
            $0.audioFormat = audioTrack?.format
            $0.imageReader = imageReader
            $0.formatsAreKnown = true
        }

        playbackWake.signal()

        var generation = 0
        var reachedEnd = false
        while true {
            let (isStopped, seek, currentGeneration, isFull) = shared.withLock { state in
                defer { state.demuxerSeek = nil }
                let isFull = state.queuedBytes >= Self.maximumQueuedBytes
                return (state.isStopped, state.demuxerSeek, state.generation, isFull)
            }

            if isStopped {
                break
            }

            if let seek {
                _ = AMediaExtractor_seekTo(extractor.extractor, seek, AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC)
                generation = currentGeneration
                reachedEnd = false
            }

            if reachedEnd || isFull {
                _ = demuxWake.wait(timeout: .now() + .milliseconds(100))
                continue
            }

            let trackIndex = Int(AMediaExtractor_getSampleTrackIndex(extractor.extractor))
            let packet = readPacket(from: extractor, trackIndex: trackIndex)
            reachedEnd = packet.isEnd

            shared.withLock { state in
                guard state.generation == generation, state.demuxerSeek == nil else {
                    return
                }

                if packet.isEnd {
                    state.videoPackets.append(packet)
                    state.audioPackets.append(packet)
                } else if trackIndex == videoTrack?.index {
                    state.videoPackets.append(packet)
                } else if trackIndex == audioTrack?.index {
                    state.audioPackets.append(packet)
                }

                state.queuedBytes += packet.bytes.count
            }

            playbackWake.signal()
        }

        // The formats belong to the extractor's tracks.
        // The decoding thread is done with them once it is told to stop.
        withExtendedLifetime(extractor) {}
    }

    private func makeImageReader(for videoTrack: MediaExtractor.Track) -> VideoImageReader? {
        guard
            let width = mediaFormatInteger(videoTrack.format, AMEDIAFORMAT_KEY_WIDTH),
            let height = mediaFormatInteger(videoTrack.format, AMEDIAFORMAT_KEY_HEIGHT)
        else {
            return nil
        }

        return VideoImageReader(width: width, height: height)
    }

    /// The sample at the extractor's position, which it then advances past. A negative `trackIndex` is the end.
    private func readPacket(from extractor: MediaExtractor, trackIndex: Int) -> Packet {
        var packet = Packet(bytes: [], microseconds: 0, isEnd: trackIndex < 0)
        if trackIndex < 0 {
            return packet
        }

        let size = max(Int(AMediaExtractor_getSampleSize(extractor.extractor)), 0)
        packet.bytes = [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            count = max(0, AMediaExtractor_readSampleData(extractor.extractor, buffer.baseAddress, size))
        }

        packet.microseconds = AMediaExtractor_getSampleTime(extractor.extractor)
        _ = AMediaExtractor_advance(extractor.extractor)
        return packet
    }

    // MARK: Decoding thread

    private final class Decoder {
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

    private struct AudioState {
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

    private func decodeLoop() {
        var setup = (isStopped: false, isKnown: false)
        while !setup.isKnown, !setup.isStopped {
            _ = playbackWake.wait(timeout: .now() + .milliseconds(100))
            setup = shared.withLock { ($0.isStopped, $0.formatsAreKnown) }
        }

        let (videoFormat, audioFormat, imageReader) = shared.withLock {
            ($0.videoFormat, $0.audioFormat, $0.imageReader)
        }

        var video = videoFormat.flatMap { Decoder(format: $0, window: imageReader?.window) }
        var audio = audioFormat.flatMap { Decoder(format: $0, window: nil) }
        if (videoFormat != nil && video == nil) || (audioFormat != nil && audio == nil) {
            onMain { $0.onFailure?() }
        }

        var audioState = AudioState()
        // The first frame is shown as a seek to the start shows it, so a paused player has a picture.
        var videoSeekTarget: (microseconds: Int64, tolerance: Int64)? = video == nil ? nil : (0, 0)
        var isWaiting = false
        var reportedEnd = false

        /// Demuxed packets taken from `shared`, waiting for room in their codec.
        var videoPackets: [Packet] = []
        var audioPackets: [Packet] = []

        defer {
            video = nil
            audio = nil
            audioOutput.withLock { $0 = nil }
            withExtendedLifetime(imageReader) {}
        }

        while true {
            let commands = shared.withLock { state in
                // A seek waits until the one in flight shows its frame, then the newest is taken.
                // Restarting the decoder for every scrub step would never finish one.
                let seek = videoSeekTarget == nil ? state.pendingSeek : nil
                defer {
                    if seek != nil {
                        state.pendingSeek = nil
                    }

                    state.speedChanged = false
                }

                return (isStopped: state.isStopped, seek: seek, speed: state.speedChanged ? state.speed : nil)
            }

            if commands.isStopped {
                return
            }

            if let speed = commands.speed {
                audioState.stretch?.speed = speed
                audioOutput.withLock { $0?.changeSpeed(to: speed) }
            }

            if let seek = commands.seek {
                let target = seek.target
                let videoCanDecodeForward = video.map {
                    !$0.outputEnded && target >= $0.decodedUpTo && target - $0.decodedUpTo < 1_000_000
                } ?? false

                let audioCanDecodeForward = audio.map { !$0.outputEnded && target >= $0.decodedUpTo } ?? true
                if !(videoCanDecodeForward && audioCanDecodeForward) {
                    shared.withLock { state in
                        state.generation += 1
                        state.demuxerSeek = target
                        state.videoPackets.removeAll()
                        state.audioPackets.removeAll()
                        state.queuedBytes = 0
                    }

                    videoPackets.removeAll()
                    audioPackets.removeAll()
                    demuxWake.signal()

                    if video != nil {
                        // Qualcomm's decoders sometimes take no input again after a flush, so a seek that goes back
                        // starts a new decoder. The old one goes first, as the reader's window takes one producer at
                        // a time.
                        video = nil
                        video = videoFormat.flatMap { Decoder(format: $0, window: imageReader?.window) }
                        if video == nil {
                            onMain { $0.onFailure?() }
                        }
                    }

                    audio?.flush()
                }

                videoSeekTarget = video == nil ? nil : (target, seek.tolerance)
                audioState.trimBefore = target
                audioState.pending.removeAll()
                audioState.stretch?.reset()
                audioState.segmentStart = target

                let speed = shared.withLock { $0.speed }
                audioOutput.withLock { $0?.discard(startingAt: target, speed: speed) }
                reportedEnd = false
                if video == nil {
                    clock.withLock { $0.seekTarget = nil }
                }
            }

            // Packets are taken under the lock and fed outside it.
            // A codec call can block, around a flush for example, and the main thread takes the same lock every frame.
            var progressed = false
            shared.withLock { state in
                videoPackets.append(contentsOf: state.videoPackets)
                audioPackets.append(contentsOf: state.audioPackets)
                state.videoPackets.removeAll(keepingCapacity: true)
                state.audioPackets.removeAll(keepingCapacity: true)
            }

            var fedBytes = 0
            while let bytes = video?.feed(from: &videoPackets) {
                fedBytes += bytes
            }

            while let bytes = audio?.feed(from: &audioPackets) {
                fedBytes += bytes
            }

            if fedBytes > 0 {
                shared.withLock { $0.queuedBytes -= fedBytes }
                progressed = true
                demuxWake.signal()
            }

            var waitMicroseconds: Int64 = isRunning ? 10_000 : 50_000
            if let video {
                if video.pendingOutput == nil, !video.outputEnded {
                    var bufferInfo = AMediaCodecBufferInfo()
                    let index = AMediaCodec_dequeueOutputBuffer(video.codec, &bufferInfo, 0)
                    if index >= 0 {
                        if bufferInfo.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0 {
                            video.outputEnded = true
                            _ = AMediaCodec_releaseOutputBuffer(video.codec, Int(index), false)
                        } else {
                            video.pendingOutput = (Int(index), bufferInfo.presentationTimeUs)
                            video.decodedUpTo = bufferInfo.presentationTimeUs
                        }

                        progressed = true
                    } else if
                        index == Int(AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED),
                        let format = AMediaCodec_getOutputFormat(video.codec)
                    {
                        let color = VideoColor(
                            range: mediaFormatInteger(format, AMEDIAFORMAT_KEY_COLOR_RANGE),
                            standard: mediaFormatInteger(format, AMEDIAFORMAT_KEY_COLOR_STANDARD)
                        )

                        AMediaFormat_delete(format)
                        shared.withLock { $0.videoColor = color }
                        progressed = true
                    }
                }

                if let pending = video.pendingOutput {
                    if let target = videoSeekTarget {
                        let isBeforeTarget = pending.microseconds < target.microseconds - target.tolerance
                        _ = AMediaCodec_releaseOutputBuffer(video.codec, pending.index, !isBeforeTarget)
                        video.pendingOutput = nil

                        if !isBeforeTarget {
                            videoSeekTarget = nil
                            clock.withLock { $0.seekTarget = nil }
                            onMain { $0.onFrame?() }
                        }

                        progressed = true
                    } else if isRunning {
                        let now = currentMicroseconds()
                        if pending.microseconds <= now + 4_000 {
                            // A frame more than a few frames late is dropped instead of shown.
                            let isLate = pending.microseconds < now - 70_000
                            _ = AMediaCodec_releaseOutputBuffer(video.codec, pending.index, !isLate)
                            video.pendingOutput = nil
                            if !isLate {
                                onMain { $0.onFrame?() }
                            }

                            progressed = true
                        } else {
                            waitMicroseconds = min(waitMicroseconds, pending.microseconds - now)
                        }
                    }
                } else if video.outputEnded, videoSeekTarget != nil {
                    videoSeekTarget = nil
                    clock.withLock { $0.seekTarget = nil }
                }
            }

            if let audio {
                if audioOutput.withLock({ $0 }) == nil, audioState.stretch != nil {
                    makeAudioOutput(&audioState)
                }

                let output = audioOutput.withLock { $0 }
                if let output, output.isDisconnected {
                    output.reopen(isPlaying: isRunning)
                }

                if
                    !audioState.pending.isEmpty,
                    let output,
                    output.freeFrames * AudioOutput.channelCount >= audioState.pending.count
                {
                    audioState.pending.withUnsafeBufferPointer { output.write($0) }
                    audioState.pending.removeAll(keepingCapacity: true)
                    progressed = true
                }

                if audioState.pending.isEmpty, !audio.outputEnded {
                    var bufferInfo = AMediaCodecBufferInfo()
                    let index = AMediaCodec_dequeueOutputBuffer(audio.codec, &bufferInfo, 0)
                    if index >= 0 {
                        decodeAudio(audio, index: Int(index), info: bufferInfo, state: &audioState)
                        progressed = true
                    } else if
                        index == Int(AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED),
                        let format = AMediaCodec_getOutputFormat(audio.codec)
                    {
                        audioState.channelCount = mediaFormatInteger(format, AMEDIAFORMAT_KEY_CHANNEL_COUNT) ?? 2
                        audioState.sampleRate = mediaFormatInteger(format, AMEDIAFORMAT_KEY_SAMPLE_RATE) ?? 44100
                        audioState.isFloat = mediaFormatInteger(format, AMEDIAFORMAT_KEY_PCM_ENCODING) == 4
                        AMediaFormat_delete(format)

                        if audioState.stretch?.sampleRate != audioState.sampleRate {
                            audioState.stretch = TimeStretch(
                                channelCount: AudioOutput.channelCount,
                                sampleRate: audioState.sampleRate
                            )

                            audioState.stretch?.speed = shared.withLock { $0.speed }
                            audioOutput.withLock { $0 = nil }
                        }

                        progressed = true
                    }
                }
            }

            if isRunning {
                let output = audioOutput.withLock { $0 }
                let videoEnded = video?.outputEnded ?? true
                let audioEnded = audio.map {
                    $0.outputEnded && audioState.pending.isEmpty && (output?.bufferedFrames ?? 0) == 0
                } ?? true

                if videoEnded, audioEnded, !reportedEnd {
                    reportedEnd = true
                    onMain { $0.onEnd?() }
                }

                let starved = if audio != nil {
                    !audioEnded && (output?.bufferedFrames ?? 0) == 0
                } else {
                    !videoEnded && video?.pendingOutput == nil && shared.withLock { $0.videoPackets.isEmpty }
                }

                if starved != isWaiting {
                    isWaiting = starved
                    onMain { $0.onWaitingChange?(starved) }
                }
            } else if isWaiting {
                isWaiting = false
                onMain { $0.onWaitingChange?(false) }
            }

            if !progressed {
                let timeout = Int(max(waitMicroseconds, 1_000))
                _ = playbackWake.wait(timeout: .now() + .microseconds(timeout))
            }
        }
    }

    private func makeAudioOutput(_ state: inout AudioState) {
        guard let output = AudioOutput(sampleRate: state.sampleRate) else {
            return
        }

        output.volume = volume
        output.discard(startingAt: state.segmentStart, speed: state.stretch?.speed ?? 1)
        if isRunning {
            output.start()
        }

        audioOutput.withLock { $0 = output }
    }

    /// Converts the decoded buffer at `index` to stereo float, drops what precedes a seek's target, and stretches it.
    private func decodeAudio(_ audio: Decoder, index: Int, info: AMediaCodecBufferInfo, state: inout AudioState) {
        defer { _ = AMediaCodec_releaseOutputBuffer(audio.codec, index, false) }

        if info.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0 {
            audio.outputEnded = true
        }

        var capacity = 0
        guard info.size > 0, let buffer = AMediaCodec_getOutputBuffer(audio.codec, index, &capacity) else {
            return
        }

        if state.stretch == nil {
            state.stretch = TimeStretch(channelCount: AudioOutput.channelCount, sampleRate: state.sampleRate)
            state.stretch?.speed = shared.withLock { $0.speed }
        }

        let bytesPerSample = state.isFloat ? 4 : 2
        let channelCount = max(state.channelCount, 1)
        let frameCount = Int(info.size) / (bytesPerSample * channelCount)
        let start = UnsafeRawPointer(buffer + Int(info.offset))
        let decodedMicroseconds = Int64(frameCount) * 1_000_000 / Int64(state.sampleRate)
        audio.decodedUpTo = info.presentationTimeUs + decodedMicroseconds

        var firstFrame = 0
        if let trimBefore = state.trimBefore {
            let framesBefore = (trimBefore - info.presentationTimeUs) * Int64(state.sampleRate) / 1_000_000
            if framesBefore >= Int64(frameCount) {
                return
            }

            firstFrame = Int(max(framesBefore, 0))
            state.trimBefore = nil
        }

        let isFloat = state.isFloat
        func sample(_ frame: Int, _ channel: Int) -> Float {
            let offset = frame * channelCount + min(channel, channelCount - 1)
            if isFloat {
                return start.load(fromByteOffset: offset * 4, as: Float.self)
            }

            return Float(start.load(fromByteOffset: offset * 2, as: Int16.self)) / 32768
        }

        var stereo = [Float](repeating: 0, count: (frameCount - firstFrame) * AudioOutput.channelCount)
        for frame in firstFrame ..< frameCount {
            stereo[(frame - firstFrame) * 2] = sample(frame, 0)
            stereo[(frame - firstFrame) * 2 + 1] = sample(frame, 1)
        }

        state.pending = stereo.withUnsafeBufferPointer { state.stretch!.process($0) }
    }
}
#endif
