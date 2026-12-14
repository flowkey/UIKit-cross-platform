import Testing
@testable import UIKit

/// The matrix the video plane shader converts with, checked against the ITU-R definitions of each model and range.
struct YCbCrToRGBTests {
    /// Narrow range: black is Y 16, white Y 235, and BT.709 red is (Y, Cb, Cr) = (62.6, 102.3, 240) of 255.
    @Test func narrowRangeBT709TakesBlackWhiteAndRedToRGB() {
        let color = VideoColor(isFullRange: false, matrixCoefficients: .bt709)
        let matrix = color.ycbcrToRGB(pictureHeight: 1080)
        expect(rgb(of: (16, 128, 128), with: matrix), near: (0, 0, 0))
        expect(rgb(of: (235, 128, 128), with: matrix), near: (1, 1, 1))
        expect(rgb(of: (62.56, 102.34, 240), with: matrix), near: (1, 0, 0))
    }

    /// Full range: black is Y 0, white Y 255, and BT.601 blue is (Y, Cb, Cr) = (29.1, 255.5, 107.3) of 255.
    @Test func fullRangeBT601TakesBlackWhiteAndBlueToRGB() {
        let color = VideoColor(isFullRange: true, matrixCoefficients: .bt601)
        let matrix = color.ycbcrToRGB(pictureHeight: 1080)
        expect(rgb(of: (0, 128, 128), with: matrix), near: (0, 0, 0))
        expect(rgb(of: (255, 128, 128), with: matrix), near: (1, 1, 1))
        expect(rgb(of: (29.07, 255.5, 107.27), with: matrix), near: (0, 0, 1))
    }

    /// BT.2020 green in narrow range is (Y, Cb, Cr) = (164.5, 47.3, 25) of 255.
    @Test func narrowRangeBT2020TakesGreenToRGB() {
        let color = VideoColor(isFullRange: false, matrixCoefficients: .bt2020)
        let matrix = color.ycbcrToRGB(pictureHeight: 1080)
        expect(rgb(of: (164.48, 47.28, 25.01), with: matrix), near: (0, 1, 0))
    }

    private func rgb(of ycbcr: (Float, Float, Float), with columns: [SIMD4<Float>]) -> SIMD4<Float> {
        columns[0] * (ycbcr.0 / 255) + columns[1] * (ycbcr.1 / 255) + columns[2] * (ycbcr.2 / 255) + columns[3]
    }

    private func expect(
        _ rgb: SIMD4<Float>,
        near expected: (Float, Float, Float),
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let difference = rgb - SIMD4(expected.0, expected.1, expected.2, 1)
        #expect(pointwiseMax(difference, -difference).max() < 0.01, "\(rgb)", sourceLocation: sourceLocation)
    }
}
