#if os(Android)
import Android
import Testing
@testable import UIKit

struct FileTests {
    @Test(arguments: [
        ("dir/file.txt", "file.txt"),
        ("/dir/sub/", "sub"),
        ("file", "file"),
        ("/", "/"),
    ])
    func lastPathComponentIsFoundations(path: String, component: String) {
        #expect(URL(fileURLWithPath: path).lastPathComponent == component)
    }

    @Test func readsAFilesBytes() throws {
        let directory = try #require(getenv("UIKIT_TEST_MEDIA"))
        let path = String(cString: directory) + "/audio-only.m4a"

        let bytes = try [UInt8](contentsOf: URL(fileURLWithPath: path))
        let descriptor = open(path, O_RDONLY)
        defer { close(descriptor) }

        #expect(bytes.count == Int(lseek(descriptor, 0, SEEK_END)))
    }

    /// A file that exists but has no size, as a process file seeks to no end, is unreadable rather than missing.
    @Test func aFileWithoutASizeIsUnreadable() {
        let path = "/proc/self/stat"
        #expect(throws: DataReadingError.unreadableFile(path), performing: { try [UInt8](contentsOf: path) })
    }
}
#endif
