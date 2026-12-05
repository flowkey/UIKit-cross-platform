import Testing
@testable import UIKit

struct ChunkedReadingTests {
    /// A sample larger than the reader's buffer, as a high-bitrate keyframe is, is read whole.
    @Test func aReadLongerThanOneChunkIsReadWhole() {
        let file = (0 ..< 2_500).map { UInt8(truncatingIfNeeded: $0) }
        var copied: [UInt8] = []

        let byteCount = readInChunks(byteCount: file.count, readChunk: { copiedByteCount, remainingByteCount in
            let chunk = file[copiedByteCount ..< copiedByteCount + min(remainingByteCount, 1_000)]
            copied += chunk
            return chunk.count
        })

        #expect(byteCount == file.count)
        #expect(copied == file)
    }

    @Test func theEndOfTheFileEndsTheRead() {
        let byteCount = readInChunks(byteCount: 100, readChunk: { copiedByteCount, _ in copiedByteCount == 0 ? 40 : 0 })
        #expect(byteCount == 40)
    }

    @Test func anErrorBeforeAnyBytesIsReported() {
        #expect(readInChunks(byteCount: 100, readChunk: { _, _ in -2 }) == -2)
    }
}
