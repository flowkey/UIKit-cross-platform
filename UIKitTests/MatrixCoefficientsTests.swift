import Testing
@testable import UIKit

struct MatrixCoefficientsTests {
    /// Every entry of the table, as `ColorUtils` maps a standard to its matrix coefficients.
    @Test(arguments: [
        (0, MatrixCoefficients.unspecified),
        (1, .bt709),
        (2, .bt601),
        (3, .bt709),
        (4, .bt601),
        (5, .smpte240M),
        (6, .bt2020),
        (7, .bt2020ConstantLuminance),
        (8, .bt470M),
        (9, .bt2020),
        (10, .bt601),
    ])
    func tableStandards(standard: Int, coefficients: MatrixCoefficients) {
        #expect(matrixCoefficients(ofStandard: standard) == coefficients)
    }

    /// Packed standards hold the coefficients in steps of seven primaries, and vendor ones in the high byte.
    @Test(arguments: [
        (64, MatrixCoefficients.unspecified),
        (71, .bt709),
        (112, .bt2020ConstantLuminance),
        (0x10000, .unspecified),
        (0x10500, .bt2020),
    ])
    func packedAndVendorStandards(standard: Int, coefficients: MatrixCoefficients) {
        #expect(matrixCoefficients(ofStandard: standard) == coefficients)
    }

    /// A vendor's own coefficients, from 7 up, name none the GPU knows.
    @Test(arguments: [-1, 11, 63, 113, 0xFFFF, 0x10700, 0x1FFFF, 0x20000])
    func unknownStandards(standard: Int) {
        #expect(matrixCoefficients(ofStandard: standard) == nil)
    }

    @Test(arguments: [
        (MatrixCoefficients.bt709, 480, YCbCrModel.bt709),
        (.smpte240M, 480, .bt709),
        (.bt601, 1080, .bt601),
        (.bt470M, 1080, .bt601),
        (.bt2020, 480, .bt2020),
        (.bt2020ConstantLuminance, 2160, .bt2020),
        (.unspecified, 720, .bt709),
        (.unspecified, 719, .bt601),
    ])
    func signaledCoefficientsWinOverThePictureSize(
        coefficients: MatrixCoefficients,
        pictureHeight: Int,
        model: YCbCrModel
    ) {
        let color = VideoColor(isFullRange: false, matrixCoefficients: coefficients)
        #expect(color.model(pictureHeight: pictureHeight) == model)
    }

    @Test func unsignaledVideoIsBT709FromHDUp() {
        #expect(VideoColor().model(pictureHeight: 1080) == .bt709)
        #expect(VideoColor().model(pictureHeight: 576) == .bt601)
    }
}
