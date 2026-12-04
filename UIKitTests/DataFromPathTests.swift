import Foundation
import Testing
@testable import UIKit

struct DataFromPathTests {
    @Test func readsAFile() throws {
        let path = NSTemporaryDirectory() + "DataFromPathTests-\(UUID().uuidString)"
        try Foundation.Data([1, 2, 3]).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }

        #expect(UIKit.Data._fromPathCrossPlatform(path) == [1, 2, 3])
    }

    /// A pipe has no size, which SDL reports as -1.
    @Test func aFileWithoutASizeReadsAsNothing() throws {
        let path = NSTemporaryDirectory() + "DataFromPathTests-\(UUID().uuidString)"
        try #require(mkfifo(path, 0o600) == 0)
        defer { unlink(path) }

        // Opening a pipe to read waits for a writer.
        let writer = Thread(block: {
            let descriptor = open(path, O_WRONLY)
            close(descriptor)
        })

        writer.start()
        #expect(UIKit.Data._fromPathCrossPlatform(path) == nil)
    }
}
