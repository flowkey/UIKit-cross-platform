#if os(Android)
import Android
import Dispatch
import Testing
@testable import UIKit

/// A file of `Media`, which the test script pushes to the directory `UIKIT_TEST_MEDIA` names.
///
/// `onRelease` runs once the demuxer and everything else reading the file have let go of it.
func testMediaSource(named name: String, onRelease: @escaping @Sendable () -> Void) throws -> MediaSource {
    let directory = try #require(getenv("UIKIT_TEST_MEDIA"), "UIKIT_TEST_MEDIA names no directory")
    let file = try #require(TestMediaFile(path: String(cString: directory) + "/" + name, onRelease: onRelease))
    return MediaSource(size: { file.size }, read: { file.read(at: $0, into: $1, byteCount: $2) })
}

private final class TestMediaFile: Sendable {
    private let descriptor: Int32
    private let onRelease: @Sendable () -> Void
    let size: Int64

    init?(path: String, onRelease: @escaping @Sendable () -> Void) {
        descriptor = open(path, O_RDONLY)
        if descriptor < 0 {
            return nil
        }

        size = Int64(lseek(descriptor, 0, SEEK_END))
        self.onRelease = onRelease
    }

    func read(at position: Int64, into destination: UnsafeMutableRawPointer, byteCount: Int) -> Int {
        pread(descriptor, destination, byteCount, off_t(position))
    }

    deinit {
        close(descriptor)
        onRelease()
    }
}

/// Waits on the main actor until `condition` holds, for at most `seconds`. Returns whether it held.
@MainActor
func wait(seconds: Double, until condition: () -> Bool) async -> Bool {
    let deadline = DispatchTime.now() + seconds
    while !condition() {
        if DispatchTime.now() > deadline {
            return false
        }

        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    return true
}
#endif
