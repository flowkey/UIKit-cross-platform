#if os(Android)
import CAndroidMedia
import Synchronization

extension AudioOutput {
    /// The media time heard at `nanoseconds` of `CLOCK_MONOTONIC`, or nil before the stream reports a timestamp.
    func presentedMicroseconds(at nanoseconds: Int64) -> Int64? {
        guard let (presentedFrame, presentedAt) = streamTimestamp else {
            return nil
        }

        let anchor = anchor.load(ordering: .acquiring)
        let readFrame = readIndex.load(ordering: .acquiring)
        let anchorFrame = Int(truncatingIfNeeded: anchor.first)

        let framesSinceAnchor = Int(truncatingIfNeeded: presentedFrame).saturatingSubtracting(anchorFrame)
        let anchoredRingIndex = Int(truncatingIfNeeded: anchor.second).saturatingAdding(max(framesSinceAnchor, 0))
        let ringIndex = min(anchoredRingIndex, readFrame)

        return segments.withLock { segments in
            let presented = Self.microseconds(at: ringIndex, in: segments, sampleRate: sampleRate)
            let readUpTo = Self.microseconds(at: readFrame, in: segments, sampleRate: sampleRate)

            let speed = segments.segment(containing: ringIndex).speed
            let nanosecondsSincePresented = Double(nanoseconds) - Double(presentedAt)
            let sincePresented = ringIndex < readFrame ? nanosecondsSincePresented / 1000 * speed : 0
            return min(presented.saturatingAdding(Int64(saturating: max(sincePresented, 0))), readUpTo)
        }
    }

    func render(into output: UnsafeMutablePointer<Float>, frameCount: Int) {
        var readFrame = readIndex.load(ordering: .relaxed)
        let discardFrame = discardBefore.load(ordering: .acquiring)
        if readFrame < discardFrame {
            readFrame = discardFrame
            needsAnchor.store(true, ordering: .relaxed)
        }

        let available = writeIndex.load(ordering: .acquiring) - readFrame
        let frames = max(0, min(available, frameCount))
        if frames > 0, needsAnchor.load(ordering: .relaxed) {
            let anchorFrames = WordPair(
                first: UInt(truncatingIfNeeded: outputFrames.load(ordering: .relaxed)),
                second: UInt(truncatingIfNeeded: readFrame)
            )

            anchor.store(anchorFrames, ordering: .releasing)
            needsAnchor.store(false, ordering: .relaxed)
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
            needsAnchor.store(true, ordering: .relaxed)
        }

        readIndex.store(readFrame + frames, ordering: .releasing)
        outputFrames.wrappingAdd(frameCount, ordering: .relaxed)
    }
}
#endif
