import Testing
@testable import UIKit

struct PCMSamplesTests {
    /// A decoder may hand out PCM at an odd offset into its buffer.
    @Test func integerSamplesAtAnOddOffset() throws {
        let samples: [Int16] = [16384, -16384, 8192, -8192]
        let littleEndianBytes = samples.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
        let bytes: [UInt8] = [0] + littleEndianBytes

        let stereo = try bytes.withUnsafeBytes { buffer in
            let start = try #require(buffer.baseAddress) + 1
            return stereoSamples(ofPCM: start, frames: 0 ..< 2, channelCount: 2, encoding: .int16)
        }

        #expect(stereo == [0.5, -0.5, 0.25, -0.25])
    }

    @Test func monoFloatSamplesAtAnOddOffsetPlayOnBothSides() throws {
        let samples: [Float] = [0.5, -0.25]
        let bytes: [UInt8] = [0] + samples.flatMap { sample in withUnsafeBytes(of: sample) { Array($0) } }

        let stereo = try bytes.withUnsafeBytes { buffer in
            let start = try #require(buffer.baseAddress) + 1
            return stereoSamples(ofPCM: start, frames: 0 ..< 2, channelCount: 1, encoding: .float)
        }

        #expect(stereo == [0.5, 0.5, -0.25, -0.25])
    }

    @Test(arguments: [
        (0, 10, 10, true),
        (4, 6, 10, true),
        (-1, 4, 10, false),
        (4, 7, 10, false),
        (Int.max, 1, 10, false),
    ])
    func decodedBytesFitTheirBuffer(offset: Int, byteCount: Int, capacity: Int, fits: Bool) {
        #expect(decodedBytesFit(offset: offset, byteCount: byteCount, capacity: capacity) == fits)
    }
}
