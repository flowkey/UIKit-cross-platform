#if os(Android)
import CAndroidMedia
import Synchronization

extension AudioOutput {
    /// Frames the ring can take now.
    var freeFrames: Int { capacity - bufferedFrames }

    /// Frames written and neither played nor discarded.
    var bufferedFrames: Int {
        let consumedIndex = max(readIndex.load(ordering: .acquiring), discardBefore.load(ordering: .relaxed))
        return writeIndex.load(ordering: .relaxed) - consumedIndex
    }

    /// Appends interleaved stereo `samples`. The caller checks `freeFrames` first.
    func write(_ samples: UnsafeBufferPointer<Float>) {
        guard let baseAddress = samples.baseAddress else {
            return
        }

        let frames = samples.count / Self.channelCount
        var index = writeIndex.load(ordering: .relaxed)
        var sourceFrame = 0
        while sourceFrame < frames {
            let position = index % capacity
            let chunkFrames = min(frames - sourceFrame, capacity - position)
            (ring + position * Self.channelCount).update(
                from: baseAddress + sourceFrame * Self.channelCount,
                count: chunkFrames * Self.channelCount
            )

            sourceFrame += chunkFrames
            index += chunkFrames
        }

        writeIndex.store(index, ordering: .releasing)
    }

    /// Drops everything written. What is written next starts at `microseconds`, played at `speed`.
    func discard(startingAt microseconds: Int64, speed: Double) {
        let start = writeIndex.load(ordering: .relaxed)
        segments.withLock { $0 = [Segment(ringStart: start, microseconds: microseconds, speed: speed)] }
        discardBefore.store(start, ordering: .releasing)
    }

    /// Plays what is written next at `speed`.
    func changeSpeed(to speed: Double) {
        let start = writeIndex.load(ordering: .relaxed)
        segments.withLock { segments in
            let microseconds = Self.microseconds(at: start, in: segments, sampleRate: sampleRate)
            segments.removeAll { $0.ringStart >= start }
            segments.append(Segment(ringStart: start, microseconds: microseconds, speed: speed))
        }
    }

    /// The media time of the next frame written.
    var writtenMicroseconds: Int64 {
        let index = writeIndex.load(ordering: .relaxed)
        return segments.withLock { Self.microseconds(at: index, in: $0, sampleRate: sampleRate) }
    }

    static func microseconds(at ringIndex: Int, in segments: [Segment], sampleRate: Int) -> Int64 {
        let segment = segments.last { $0.ringStart <= ringIndex } ?? segments[0]
        let frames = max(ringIndex - segment.ringStart, 0)
        return segment.microseconds + Int64(Double(frames) * 1_000_000 * segment.speed / Double(sampleRate))
    }
}
#endif
