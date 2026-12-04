/// Recently read blocks of a file, which serve the demuxer's reads.
///
/// The demuxer reads a couple of kilobytes at a time, and on Android each read of the file crosses into the JVM.
/// Reading whole blocks makes that one crossing per block.
struct ReadBlocks {
    let blockSize: Int
    let maximumBlockCount: Int
    /// The blocks kept by index, each with the turn it was last used, so a read finds its block without a search.
    private var blocks: [Int64: (bytes: [UInt8], lastUse: Int)] = [:]
    private var useCount = 0

    init(blockSize: Int, maximumBlockCount: Int) {
        self.blockSize = blockSize
        self.maximumBlockCount = maximumBlockCount
    }

    /// Copies `byteCount` bytes at `position` into `destination`, and fewer only at the end of the file.
    ///
    /// `readBlock` copies the block at a position as the file's reader does. The result is the bytes copied, 0 at the
    /// end of the file, or `readBlock`'s negative result on an error before any bytes.
    mutating func read(
        at position: Int64,
        into destination: UnsafeMutableRawPointer,
        byteCount: Int,
        readBlock: (_ position: Int64, _ destination: UnsafeMutableRawPointer, _ byteCount: Int) -> Int
    ) -> Int {
        let blockSize = Int64(self.blockSize)
        return readInChunks(byteCount: byteCount, readChunk: { copiedByteCount, remainingByteCount in
            let chunkPosition = position.saturatingAdding(Int64(copiedByteCount))
            let blockIndex = chunkPosition / blockSize
            let block = self.block(at: blockIndex, readBlock: readBlock)
            guard case .success(let bytes) = block else {
                return block.errorCode
            }

            let offset = Int(chunkPosition - blockIndex * blockSize)
            let count = min(remainingByteCount, bytes.count - offset)
            if count <= 0 {
                return 0
            }

            bytes.withUnsafeBytes { buffer in
                if let start = buffer.baseAddress {
                    (destination + copiedByteCount).copyMemory(from: start + offset, byteCount: count)
                }
            }

            return count
        })
    }

    /// The block at `index`, read when it isn't kept. A block shorter than the others is the file's last.
    private mutating func block(
        at index: Int64,
        readBlock: (_ position: Int64, _ destination: UnsafeMutableRawPointer, _ byteCount: Int) -> Int
    ) -> BlockRead {
        useCount += 1
        if let bytes = blocks[index]?.bytes {
            blocks[index]?.lastUse = useCount
            return .success(bytes)
        }

        var bytesRead = 0
        let bytes = [UInt8](unsafeUninitializedCapacity: blockSize, initializingWith: { buffer, count in
            if let start = buffer.baseAddress {
                bytesRead = readBlock(index.saturatingMultiplied(by: Int64(blockSize)), start, blockSize)
            }

            count = min(max(bytesRead, 0), blockSize)
        })

        if bytesRead < 0 {
            return .failure(bytesRead)
        }

        // Searching for the least recently used block costs little beside the read that replaces it.
        if
            blocks.count >= maximumBlockCount,
            let leastRecentlyUsed = blocks.min(by: { $0.value.lastUse < $1.value.lastUse })
        {
            blocks[leastRecentlyUsed.key] = nil
        }

        blocks[index] = (bytes, useCount)
        return .success(bytes)
    }

    private enum BlockRead {
        case success([UInt8])
        /// The reader's negative result.
        case failure(Int)

        var errorCode: Int {
            if case .failure(let code) = self {
                return code
            }

            return 0
        }
    }
}
