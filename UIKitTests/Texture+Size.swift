import GPUCore
@testable import UIKit

extension CGImage {
    @MainActor
    convenience init?(size: CGSize, bytesPerPixel: Int32 = 4, sourceData: Data?) {
        let format: GPUTextureFormat = switch bytesPerPixel {
        case 1: .alpha8Unorm
        case 2: .luminanceAlpha8Unorm
        default: .rgba8Unorm
        }

        self.init(
            width: Int(size.width),
            height: Int(size.height),
            format: format,
            pixels: nil,
            bytesPerRow: 0,
            isRenderTarget: false,
            alphaInfo: format == .alpha8Unorm ? .alphaOnly : .last,
            sourceData: sourceData
        )
    }
}
