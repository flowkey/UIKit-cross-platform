//
//  Texture+Size.swift
//  UIKitTests
//
//  Created by Chris on 13.07.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

@testable import UIKit

extension CGImage {
    @MainActor
    convenience init?(size: CGSize, bytesPerPixel: Int32 = 4, sourceData: Data? = nil) {
        let format: GPUTextureFormat = bytesPerPixel == 1 ? .alpha8 : bytesPerPixel == 2 ? .luminanceAlpha8 : .rgba8
        self.init(
            width: Int(size.width), height: Int(size.height), format: format, pixels: nil, bytesPerRow: 0,
            alphaInfo: format == .alpha8 ? .alphaOnly : .last, sourceData: sourceData)
    }
}
