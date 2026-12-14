internal import SDL

#if os(macOS)
import Foundation
#else
import RegexBuilder
import _StringProcessing
#endif

public final class UIImage: Sendable {
    public let cgImage: CGImage
    public let size: CGSize
    public let scale: CGFloat

    public init(cgImage: CGImage, scale: CGFloat) {
        self.cgImage = cgImage
        self.scale = scale
        self.size = CGSize(
            width: CGFloat(cgImage.width) / scale,
            height: CGFloat(cgImage.height) / scale
        )
    }

    /// As on iOS: if no file extension is provided, assume `.png`.
    @MainActor
    public convenience init?(named name: String) {
        let (pathWithoutExtension, fileExtension) = name.pathAndExtension()

        // e.g. ["@3x", "@2x", ""]
        let scale = Int(UIScreen.main.scale.rounded())
        let possibleScaleStrings = stride(from: scale, to: 1, by: -1)
            .map { "@\($0)x" }
            + [""] // it's possible to have no scale string (e.g. "image.png")

        for scaleString in possibleScaleStrings {
            let attemptedFilePath = "\(pathWithoutExtension)\(scaleString)\(fileExtension)"
            if let data = Data._fromPathCrossPlatform(attemptedFilePath) {
                self.init(data: data, scale: attemptedFilePath.extractImageScale())
                return
            }
        }

        print("Couldn't find image named", name)

        return nil
    }

    @MainActor
    public convenience init?(path: String) {
        guard let data = Data._fromPathCrossPlatform(path) else { return nil }
        self.init(data: data, scale: path.extractImageScale())
    }

    @MainActor
    public convenience init?(data: Data) {
        self.init(data: data, scale: 1.0) // matches iOS
    }

    @MainActor
    private convenience init?(data: Data, scale: CGFloat) {
        guard let cgImage = CGImage(data) else {
            return nil
        }

        self.init(cgImage: cgImage, scale: scale)
    }
    
    public func resizableImage(withCapInsets capInsets: UIEdgeInsets) -> UIImage {
        return self
    }

    public enum RenderingMode: Sendable {
        case automatic, alwaysOriginal, alwaysTemplate
    }

    @MainActor
    public func withTintColor(_ color: UIColor) -> UIImage {
        withTintColor(color, renderingMode: .automatic)
    }

    /// The image's alpha, filled with `color`.
    @MainActor
    public func withTintColor(_ color: UIColor, renderingMode: RenderingMode) -> UIImage {
        let width = cgImage.width
        let height = cgImage.height
        guard
            let pixels = cgImage.rgbaPixels(),
            let byteCount = CGImage.byteCount(width: width, height: height, bytesPerPixel: 4),
            pixels.count == byteCount
        else {
            return self
        }

        var tinted = [UInt8](repeating: 0, count: byteCount)
        for pixel in 0 ..< width * height {
            tinted[pixel * 4] = color.redValue
            tinted[pixel * 4 + 1] = color.greenValue
            tinted[pixel * 4 + 2] = color.blueValue
            tinted[pixel * 4 + 3] = UInt8((UInt16(pixels[pixel * 4 + 3]) * UInt16(color.alphaValue) + 127) / 255)
        }

        let image = tinted.withUnsafeBytes {
            CGImage(
                width: width,
                height: height,
                format: .rgba8Unorm,
                pixels: $0,
                bytesPerRow: width * 4,
                isRenderTarget: false,
                alphaInfo: .last,
                sourceData: nil
            )
        }

        guard let image else {
            return self
        }

        return UIImage(cgImage: image, scale: scale)
    }
}

private extension String {
    #if os(macOS)
    func pathAndExtension() -> (pathWithoutExtension: String, fileExtension: String) {
        let path = self.asAbsolutePath()
        let pathExtension = (path as NSString).pathExtension
        let pathWithoutExtension = (path as NSString).deletingPathExtension
        return (pathWithoutExtension, "." + (pathExtension.isEmpty ? "png" : pathExtension))
    }

    func extractImageScale() -> CGFloat {
        let pathWithoutExtension = (self as NSString).deletingPathExtension
        if pathWithoutExtension.hasSuffix("@3x") {
            return 3.0
        } else if pathWithoutExtension.hasSuffix("@2x") {
            return 2.0
        } else {
            return 1.0
        }
    }
    #else
    func pathAndExtension() -> (pathWithoutExtension: String, fileExtension: String) {
        let regex = Regex {
            Capture {
                OneOrMore(.any, .reluctant)
            }
            Optionally {
                Capture {
                    "."
                    OneOrMore(.word)
                    Anchor.endOfLine
                }
            }
        }

        let path = self.asAbsolutePath()
        let result = try! regex.wholeMatch(in: path)!

        return (String(result.1), String(result.2 ?? ".png"))
    }

    func extractImageScale() -> CGFloat {
        let regex = Regex {
            "@"
            TryCapture { One(.digit) } transform: { CGFloat($0) }
            "x"
            Optionally {
              "."
              OneOrMore(CharacterClass(.word))
            }
        }

        if let result = self.firstMatch(of: regex) {
            return result.output.1
        }

        return 1.0
    }
    #endif

    private func asAbsolutePath() -> String {
        #if os(macOS)
        if !self.hasPrefix("/") {
            return Bundle(for: UIImage.self).path(forResource: self, ofType: nil) ?? self
        }
        // Mac can fall through to the following code if we already have an absolute path:
        #endif
        // Android doesn't need absolute paths:
        return self
    }
}
