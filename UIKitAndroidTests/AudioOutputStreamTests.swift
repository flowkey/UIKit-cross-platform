#if os(Android)
import Android
import Dispatch
import Synchronization
import Testing
@testable import UIKit

@Suite(.serialized)
struct AudioOutputStreamTests {
    /// A disconnect reopens the stream on the decoding thread while the main thread reads the clock and plays.
    @Test func noStreamIsUsedAfterItIsClosed() throws {
        let streams = FakeStreams()
        let output = try #require(AudioOutput(sampleRate: 48000, streamCalls: streams.calls))
        let shared = SharedOutput(output)

        let reopening = DispatchGroup()
        DispatchQueue.global().async(group: reopening) {
            for _ in 0 ..< 2000 {
                output.streamDidDisconnect()
                shared.audioOutput.reopenIfDisconnected(isPlaying: { true })
            }

            shared.isReopening.store(false, ordering: .releasing)
        }

        while shared.isReopening.load(ordering: .acquiring) {
            _ = shared.audioOutput.presentedMicroseconds(at: 0)
            shared.audioOutput.start()
            shared.audioOutput.pause()
        }

        reopening.wait()
        #expect(streams.callsOnClosedStreams == 0)
    }

    /// A `play()` that lands while the decoding thread reopens the stream plays the new stream.
    @Test func aPlayDuringAReopenStartsTheNewStream() throws {
        let streams = FakeStreams()
        let output = try #require(AudioOutput(sampleRate: 48000, streamCalls: streams.calls))
        let shared = SharedOutput(output)
        output.streamDidDisconnect()

        shared.audioOutput.reopenIfDisconnected(isPlaying: { shared.playWhileReading() })

        shared.playing.wait()
        let stream = try #require(streams.newestStream)
        #expect(streams.isStarted(stream))
    }

    /// A `play()` that lands while the decoding thread makes the output plays it.
    @Test func aPlayDuringTheOutputsMakingStartsIt() throws {
        let streams = FakeStreams()
        let output = try #require(AudioOutput(sampleRate: 48000, streamCalls: streams.calls))
        let shared = SharedOutput(nil)

        shared.audioOutput.store(output, isPlaying: { shared.playWhileReading() })

        shared.playing.wait()
        let stream = try #require(streams.newestStream)
        #expect(streams.isStarted(stream))
    }

    /// A failed open still runs `deinit`, which frees the ring, so freeing it twice aborts the test.
    @Test func anOutputWhoseStreamFailsToOpenIsNil() {
        let streams = AudioStreamCalls(
            open: { _ in nil },
            close: { _ in },
            requestStart: { _ in },
            requestPause: { _ in },
            timestamp: { _ in nil }
        )

        #expect(AudioOutput(sampleRate: 48000, streamCalls: streams) == nil)
    }
}

/// An output shared as `MediaPlayback` shares it, with a player's running state.
private final class SharedOutput: Sendable {
    let audioOutput: Mutex<AudioOutput?>
    let isReopening = Atomic(true)
    let isRunning = Atomic(false)
    let playing = DispatchGroup()

    init(_ output: AudioOutput?) {
        audioOutput = Mutex(output)
    }

    /// Reads whether the player runs, as the decoding thread does, and has `play()` land right after the read.
    func playWhileReading() -> Bool {
        let wasRunning = isRunning.load(ordering: .acquiring)
        // A queue of its own gets a thread even while other tests keep the shared ones busy.
        DispatchQueue(label: "AudioOutputStreamTests.play").async(group: playing) {
            self.isRunning.store(true, ordering: .releasing)
            self.audioOutput.start()
        }

        // The play runs before the caller goes on, unless the caller holds the lock it needs.
        _ = playing.wait(timeout: .now() + .milliseconds(200))
        return wasRunning
    }
}

/// Streams that count the calls made on a stream after it was closed, and know which ones play.
///
/// Each call and each close takes a little while, as AAudio's do, so a call and a close on two threads overlap.
private final class FakeStreams: Sendable {
    private struct State {
        var lastStream = 0
        var closedStreams: Set<Int> = []
        var startedStreams: Set<Int> = []
        var callsOnClosedStreams = 0
    }

    private let state = Mutex(State())

    var callsOnClosedStreams: Int { state.withLock { $0.callsOnClosedStreams } }

    /// The stream opened last, which an output that reopened its stream uses.
    var newestStream: OpaquePointer? { state.withLock { OpaquePointer(bitPattern: $0.lastStream) } }

    var calls: AudioStreamCalls {
        AudioStreamCalls(
            open: { _ in self.open() },
            close: { self.close($0) },
            requestStart: { stream in
                self.use(stream)
                self.state.withLock { _ = $0.startedStreams.insert(Int(bitPattern: stream)) }
            },
            requestPause: { stream in
                self.use(stream)
                self.state.withLock { _ = $0.startedStreams.remove(Int(bitPattern: stream)) }
            },
            timestamp: { stream in
                self.use(stream)
                return (frame: 0, nanoseconds: 0)
            }
        )
    }

    func isStarted(_ stream: OpaquePointer) -> Bool {
        state.withLock { $0.startedStreams.contains(Int(bitPattern: stream)) }
    }

    private func open() -> OpaquePointer? {
        let stream = state.withLock { state in
            state.lastStream += 1
            return state.lastStream
        }

        return OpaquePointer(bitPattern: stream)
    }

    private func close(_ stream: OpaquePointer) {
        state.withLock { _ = $0.closedStreams.insert(Int(bitPattern: stream)) }
        usleep(20)
    }

    private func use(_ stream: OpaquePointer) {
        let wasClosed = isClosed(stream)
        usleep(20)
        if wasClosed || isClosed(stream) {
            state.withLock { $0.callsOnClosedStreams += 1 }
        }
    }

    private func isClosed(_ stream: OpaquePointer) -> Bool {
        state.withLock { $0.closedStreams.contains(Int(bitPattern: stream)) }
    }
}
#endif
