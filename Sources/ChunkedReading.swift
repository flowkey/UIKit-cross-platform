/// Reads `byteCount` bytes with `readChunk`, which may copy fewer than it is asked for.
///
/// `readChunk` gets the bytes copied so far and the bytes still wanted. It returns how many it copied, 0 at the end,
/// or a negative number on an error. The result is the bytes copied, or `readChunk`'s result when it copied none.
func readInChunks(byteCount: Int, readChunk: (_ copiedByteCount: Int, _ remainingByteCount: Int) -> Int) -> Int {
    var copiedByteCount = 0
    while copiedByteCount < byteCount {
        let bytesRead = readChunk(copiedByteCount, byteCount - copiedByteCount)
        if bytesRead <= 0 {
            return copiedByteCount > 0 ? copiedByteCount : bytesRead
        }

        copiedByteCount += min(bytesRead, byteCount - copiedByteCount)
    }

    return copiedByteCount
}
