#if os(Android)
import CAndroidMedia
import Testing
@testable import UIKit

struct VideoPlanesTests {
    @Test func semiPlanarChromaIsCopiedAsCbCrPairs() throws {
        let buffer: [UInt8] = [
            1, 2, 3, 4, 0, 0,
            5, 6, 7, 8, 0, 0,
            10, 20, 11, 21, 0, 0,
        ]

        let layout = try #require(layout(width: 4, height: 2) {
            AMediaFormat_setInt32($0, MediaFormatKey.colorFormat, Int32(ColorFormat.semiPlanar))
            AMediaFormat_setInt32($0, MediaFormatKey.stride, 6)
        })

        let planes = try #require(copy(buffer, layout: layout))
        #expect(planes.luma == [1, 2, 3, 4, 5, 6, 7, 8])
        guard case .interleaved(let pairs, let crIsFirst) = planes.chroma else {
            Issue.record("The chroma is not interleaved")
            return
        }

        #expect(pairs == [10, 20, 11, 21])
        #expect(!crIsFirst)
    }

    @Test func planarChromaIsCopiedAsTwoPlanes() throws {
        let buffer: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 20, 21]
        let layout = try #require(layout(width: 4, height: 2) {
            AMediaFormat_setInt32($0, MediaFormatKey.colorFormat, Int32(ColorFormat.planar))
        })

        let planes = try #require(copy(buffer, layout: layout))
        #expect(planes.luma == [1, 2, 3, 4, 5, 6, 7, 8])
        guard case .planar(let cb, let cr) = planes.chroma else {
            Issue.record("The chroma is not planar")
            return
        }

        #expect(cb == [10, 11])
        #expect(cr == [20, 21])
    }

    @Test func crCbPairsFromImageDataAreCopiedWhole() throws {
        let buffer: [UInt8] = [
            1, 2, 3, 4, 0, 0,
            5, 6, 7, 8, 0, 0,
            20, 10, 21, 11, 0, 0,
        ]

        let image = mediaImage(width: 4, height: 2, planes: [(0, 1, 6, 1, 1), (13, 2, 6, 2, 2), (12, 2, 6, 2, 2)])
        let layout = try #require(layout(width: 4, height: 2, image: image))
        let planes = try #require(copy(buffer, layout: layout))
        guard case .interleaved(let pairs, let crIsFirst) = planes.chroma else {
            Issue.record("The chroma is not interleaved")
            return
        }

        #expect(pairs == [20, 10, 21, 11])
        #expect(crIsFirst)
    }

    @Test func chromaSubsampledOtherThanByTwoHasNoLayout() {
        let image = mediaImage(width: 4, height: 2, planes: [(0, 1, 4, 1, 1), (8, 1, 2, 2, 1), (12, 1, 2, 2, 1)])
        #expect(layout(width: 4, height: 2, image: image) == nil)
    }

    @Test func bufferShorterThanItsLayoutIsNotCopied() throws {
        let layout = try #require(layout(width: 4, height: 2) {
            AMediaFormat_setInt32($0, MediaFormatKey.colorFormat, Int32(ColorFormat.planar))
        })

        #expect(copy([UInt8](repeating: 0, count: 11), layout: layout) == nil)
    }

    private func copy(_ buffer: [UInt8], layout: VideoPlanes.Layout) -> VideoPlanes? {
        buffer.withUnsafeBufferPointer { VideoPlanes(copying: $0, layout: layout) }
    }

    private func layout(width: Int32, height: Int32, image: [UInt32]) -> VideoPlanes.Layout? {
        layout(width: width, height: height) { format in
            image.withUnsafeBytes {
                AMediaFormat_setBuffer(format, MediaFormatKey.imageData, $0.baseAddress, $0.count)
            }
        }
    }

    private func layout(
        width: Int32,
        height: Int32,
        configure: (OpaquePointer) -> Void
    ) -> VideoPlanes.Layout? {
        guard let format = AMediaFormat_new() else {
            return nil
        }

        defer { AMediaFormat_delete(format) }
        AMediaFormat_setInt32(format, MediaFormatKey.width, width)
        AMediaFormat_setInt32(format, MediaFormatKey.height, height)
        configure(format)
        return VideoPlanes.Layout(of: format)
    }

    /// An 8-bit YUV `MediaImage2` with planes of offset, column and row increment, and subsampling.
    private func mediaImage(
        width: UInt32,
        height: UInt32,
        planes: [(offset: UInt32, column: UInt32, row: UInt32, horizontal: UInt32, vertical: UInt32)]
    ) -> [UInt32] {
        let yuvType: UInt32 = 1
        let header: [UInt32] = [yuvType, UInt32(planes.count), width, height, 8, 8]
        return header + planes.flatMap { [$0.offset, $0.column, $0.row, $0.horizontal, $0.vertical] }
    }
}
#endif
