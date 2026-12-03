#if os(Android)
import CAndroidMedia
import Synchronization

extension AudioOutput {
    /// The media time heard at `nanoseconds` of `CLOCK_MONOTONIC`, or nil before the stream reports a timestamp.
    func presentedMicroseconds(at nanoseconds: Int64) -> Int64? {
        guard let stream else {
            return nil
        }

        var presentedFrame: Int64 = 0
        var presentedAt: Int64 = 0
        let timestampResult = AAudioStream_getTimestamp(stream, CLOCK_MONOTONIC, &presentedFrame, &presentedAt)
        guard timestampResult == AAUDIO_OK else {
            return nil
        }

        let anchor = anchor.load(ordering: .acquiring)
        let readFrame = readIndex.load(ordering: .acquiring)
        let anchoredRingIndex = Int(anchor.second) + max(Int(presentedFrame) - Int(anchor.first), 0)
        let ringIndex = min(anchoredRingIndex, readFrame)

        return segments.withLock { segments in
            let presented = Self.microseconds(at: ringIndex, in: segments, sampleRate: sampleRate)
            let readUpTo = Self.microseconds(at: readFrame, in: segments, sampleRate: sampleRate)
            let speed = (segments.last { $0.ringStart <= ringIndex } ?? segments[0]).speed
            let sincePresented = ringIndex < readFrame ? Double(nanoseconds - presentedAt) / 1000 * speed : 0
            return min(presented + Int64(max(sincePresented, 0)), readUpTo)
        }
    }

    func render(into output: UnsafeMutablePointer<Float>, frameCount: Int) {
        var readFrame = readIndex.load(ordering: .relaxed)
        let discardFrame = discardBefore.load(ordering: .acquiring)
        if readFrame < discardFrame {
            readFrame = discardFrame
            needsAnchor = true
        }

        let available = writeIndex.load(ordering: .acquiring) - readFrame
        let frames = max(0, min(available, frameCount))
        if frames > 0, needsAnchor {
            anchor.store(WordPair(first: UInt(outputFrames), second: UInt(readFrame)), ordering: .releasing)
            needsAnchor = false
        }

        let gain = volume
        var copied = 0
        while copied < frames {
            let position = (readFrame + copied) % capacity
            let chunkFrames = min(frames - copied, capacity - position)
            let source = ring + position * Self.channelCount
            let destination = output + copied * Self.channelCount
            for sample in 0 ..< chunkFrames * Self.channelCount {
                destination[sample] = source[sample] * gain
            }

            copied += chunkFrames
        }

        if frames < frameCount {
            let silentSamples = (frameCount - frames) * Self.channelCount
            (output + frames * Self.channelCount).update(repeating: 0, count: silentSamples)
            needsAnchor = true
        }

        readIndex.store(readFrame + frames, ordering: .releasing)
        outputFrames += frameCount
    }
}
#endif
