#if os(Android)
import Synchronization

/// The calls that use an output's stream from outside its callback.
///
/// Each holds the lock, so a reopen on the decoding thread never closes a stream the main thread is using.
/// `isPlaying` is read under the lock too, so a `play()` either finds the stream or is seen by the call that makes it.
extension Mutex where Value == AudioOutput? {
    /// Makes `output` the shared output, playing when `isPlaying` says so.
    func store(_ output: sending AudioOutput, isPlaying: () -> Bool) {
        withLock { sharedOutput in
            if isPlaying() {
                output.start()
            }

            sharedOutput = output
        }
    }

    /// Opens the output's stream again once its device is gone, playing on when `isPlaying` says so.
    func reopenIfDisconnected(isPlaying: () -> Bool) {
        withLock { output in
            if let output, output.isDisconnected {
                output.reopen(isPlaying: isPlaying())
            }
        }
    }

    func start() { withLock { $0?.start() } }
    func pause() { withLock { $0?.pause() } }

    /// The media time the output presents at `nanoseconds` of `CLOCK_MONOTONIC`.
    ///
    /// Nil without an output, and nil inside before the stream reports a timestamp.
    func presentedMicroseconds(at nanoseconds: Int64) -> Int64?? {
        withLock { output in output.map { $0.presentedMicroseconds(at: nanoseconds) } }
    }
}
#endif
