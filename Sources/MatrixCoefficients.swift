/// The matrix coefficients of a video's YCbCr, as `ColorAspects::MatrixCoeffs` numbers them.
enum MatrixCoefficients: Int {
    case unspecified, bt709, bt470M, bt601, smpte240M, bt2020, bt2020ConstantLuminance
}

/// The matrix coefficients of a MediaCodec color standard, or nil for a standard that names none of them.
///
/// The standard is decoded as the platform's `ColorUtils` encodes it. Values up to 10 come from a table. From 64,
/// primaries and coefficients are packed together. From 0x10000 they are vendor values.
func matrixCoefficients(ofStandard standard: Int) -> MatrixCoefficients? {
    let table = [0, 1, 3, 1, 3, 4, 5, 6, 2, 5, 3]

    let extendedStart = 64
    let primariesCount = 7
    let coefficientsCount = 7
    let extendedEnd = extendedStart + primariesCount * coefficientsCount

    let vendorStart = 0x10000
    let vendorEnd = vendorStart + 0x100 * 0x100

    let coefficients: Int? = switch standard {
    case 0 ..< table.count: table[standard]
    case extendedStart ..< extendedEnd: (standard - extendedStart) / primariesCount
    case vendorStart ..< vendorEnd: (standard - vendorStart) / 0x100
    default: nil
    }

    return coefficients.flatMap { MatrixCoefficients(rawValue: $0) }
}

/// The YCbCr to RGB conversions a GPU's sampler offers.
enum YCbCrModel {
    case bt601, bt709, bt2020
}

/// The color signaling of a decoded video.
struct VideoColor: Equatable, Sendable {
    var isFullRange = false
    /// Nil where the stream signals none.
    var matrixCoefficients: MatrixCoefficients?

    /// The conversion for a picture `pictureHeight` pixels high.
    ///
    /// Unsignaled video is BT.709 from HD up and BT.601 below. SMPTE 240M, which GPUs lack, is near BT.709, and
    /// BT.470 M is near BT.601.
    func model(pictureHeight: Int) -> YCbCrModel {
        switch matrixCoefficients {
        case .bt709, .smpte240M: .bt709
        case .bt470M, .bt601: .bt601
        case .bt2020, .bt2020ConstantLuminance: .bt2020
        case .unspecified, nil: pictureHeight >= 720 ? .bt709 : .bt601
        }
    }
}
