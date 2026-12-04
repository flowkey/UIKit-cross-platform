#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    func play() {
        clock.withLock { clock in
            if clock.isRunning {
                return
            }

            clock.isRunning = true
            clock.anchorNanoseconds = Self.nanoseconds()
        }

        audioOutput.start()
        playbackWake.signal()
    }

    func pause() {
        let now = currentMicroseconds()
        clock.withLock { clock in
            clock.isRunning = false
            clock.anchorMicroseconds = now
        }

        audioOutput.pause()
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

    /// Lets the clock run on from now, after the seek to `target`, unless a newer seek has replaced it.
    func endClockSeek(to target: Int64) {
        clock.withLock { clock in
            guard clock.seekTarget == target else {
                return
            }

            clock.seekTarget = nil
            clock.anchorNanoseconds = Self.nanoseconds()
        }
    }

    func currentMicroseconds() -> Int64 {
        let state = clock.withLock { $0 }
        if let seekTarget = state.seekTarget {
            return seekTarget
        }

        if let endMicroseconds = state.endMicroseconds {
            return endMicroseconds
        }

        guard state.isRunning else {
            return state.anchorMicroseconds
        }

        let now = Self.nanoseconds()
        if let presented = audioOutput.presentedMicroseconds(at: now) {
            return presented ?? state.anchorMicroseconds
        }

        let hasAudio = shared.withLock { $0.audioFormat != nil }
        if hasAudio {
            return state.anchorMicroseconds
        }

        let elapsedMicroseconds = Double(now - state.anchorNanoseconds) / 1000
        return state.anchorMicroseconds.saturatingAdding(Int64(saturating: elapsedMicroseconds * state.speed))
    }

    var isRunning: Bool { clock.withLock { $0.isRunning } }

    static func nanoseconds() -> Int64 {
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        return Int64(time.tv_sec).saturatingMultiplied(by: 1_000_000_000).saturatingAdding(Int64(time.tv_nsec))
    }

    func onMain(_ body: @escaping @MainActor (MediaPlayback) -> Void) {
        Task { @MainActor [self] in body(self) }
    }
}
#endif
