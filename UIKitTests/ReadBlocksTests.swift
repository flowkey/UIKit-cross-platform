import Testing
@testable import UIKit

struct ReadBlocksTests {
    private let file = (0 ..< 10_000).map { UInt8(truncatingIfNeeded: $0) }

    /// Many small reads of one block read the file once.
    @Test func smallReadsOfOneBlockReadItOnce() {
        var blocks = ReadBlocks(blockSize: 4096, maximumBlockCount: 4)
        var blockReadCount = 0
        for position in stride(from: Int64(0), to: 4096, by: 512) {
            let bytes = read(512, at: position, from: &blocks, counting: &blockReadCount)
            #expect(bytes == Array(file[Int(position) ..< Int(position) + 512]))
        }

        #expect(blockReadCount == 1)
    }

    @Test func aReadAcrossBlocksIsWhole() {
        var blocks = ReadBlocks(blockSize: 4096, maximumBlockCount: 4)
        var blockReadCount = 0
        #expect(read(3000, at: 3000, from: &blocks, counting: &blockReadCount) == Array(file[3000 ..< 6000]))
        #expect(blockReadCount == 2)
    }

    @Test func aReadPastTheEndIsShort() {
        var blocks = ReadBlocks(blockSize: 4096, maximumBlockCount: 4)
        var blockReadCount = 0
        #expect(read(1000, at: 9500, from: &blocks, counting: &blockReadCount) == Array(file[9500...]))
        #expect(read(100, at: 10_000, from: &blocks, counting: &blockReadCount).isEmpty)
    }

    /// The least recently used block goes when another is read.
    @Test func theLeastRecentlyUsedBlockGoes() {
        var blocks = ReadBlocks(blockSize: 1024, maximumBlockCount: 2)
        var blockReadCount = 0
        for position: Int64 in [0, 1024, 0, 2048, 0, 1024] {
            _ = read(10, at: position, from: &blocks, counting: &blockReadCount)
        }

        #expect(blockReadCount == 4)
    }

    @Test func anErrorBeforeAnyBytesIsReported() {
        var blocks = ReadBlocks(blockSize: 1024, maximumBlockCount: 2)
        var destination = [UInt8](repeating: 0, count: 10)
        let result = destination.withUnsafeMutableBytes { buffer in
            buffer.baseAddress.map { blocks.read(at: 0, into: $0, byteCount: 10, readBlock: { _, _, _ in -2 }) }
        }

        #expect(result == -2)
    }

    private func read(
        _ byteCount: Int,
        at position: Int64,
        from blocks: inout ReadBlocks,
        counting blockReadCount: inout Int
    ) -> [UInt8] {
        var destination = [UInt8](repeating: 0, count: byteCount)
        let copied = destination.withUnsafeMutableBytes { buffer in
            buffer.baseAddress.map { start in
                blocks.read(
                    at: position,
                    into: start,
                    byteCount: byteCount,
                    readBlock: { blockStart, blockDestination, size in
                        blockReadCount += 1
                        return copy(from: Int(blockStart), byteCount: size, into: blockDestination)
                    }
                )
            }
        }

        return Array(destination.prefix(max(copied ?? 0, 0)))
    }

    /// Copies up to `byteCount` bytes of the file at `position`, as a reader does.
    private func copy(from position: Int, byteCount: Int, into destination: UnsafeMutableRawPointer) -> Int {
        let available = max(0, min(byteCount, file.count - position))
        file.withUnsafeBytes { buffer in
            if let start = buffer.baseAddress, available > 0 {
                destination.copyMemory(from: start + position, byteCount: available)
            }
        }

        return available
    }
}
