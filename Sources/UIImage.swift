internal import SDL
internal import SDL_gpu

#if os(macOS)
import Foundation
#else
import RegexBuilder
import _StringProcessing
#endif

@MainActor // UIImage is MainActor but CGImage is not
public class UIImage {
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

    /// As on iOS: if no file extension is provided, look for an `.svg`, rasterised at the screen's scale, or a `.png`.
    public convenience init?(named name: String) {
        let (pathWithoutExtension, fileExtension) = name.pathAndExtension()

        if fileExtension.isEmpty || fileExtension == ".svg",
           let image = UIImage.rasterisedSVG(atPath: pathWithoutExtension + ".svg", scale: UIScreen.main.scale) {
            self.init(cgImage: image, scale: UIScreen.main.scale)
            return
        }

        // e.g. ["@3x", "@2x", ""]
        let scale = Int(UIScreen.main.scale.rounded())
        let possibleScaleStrings = stride(from: scale, to: 1, by: -1)
            .map { "@\($0)x" }
            + [""] // it's possible to have no scale string (e.g. "image.png")

        for scaleString in possibleScaleStrings {
            let attemptedFilePath = "\(pathWithoutExtension)\(scaleString)\(fileExtension.isEmpty ? ".png" : fileExtension)"
            if let data = Data._fromPathCrossPlatform(attemptedFilePath) {
                self.init(data: data, scale: attemptedFilePath.extractImageScale())
                return
            }
        }

        print("Couldn't find image named", name)

        return nil
    }

    public convenience init?(path: String) {
        guard let data = Data._fromPathCrossPlatform(path) else { return nil }
        self.init(data: data, scale: path.extractImageScale())
    }

    public convenience init?(data: Data) {
        self.init(data: data, scale: 1.0) // matches iOS
    }

    private convenience init?(data: Data, scale: CGFloat) {
        guard let cgImage = CGImage(data) else {
            return nil
        }

        self.init(cgImage: cgImage, scale: scale)
    }
    
    public func resizableImage(withCapInsets capInsets: UIEdgeInsets) -> UIImage {
        return self
    }

    public enum RenderingMode {
        case automatic, alwaysOriginal, alwaysTemplate
    }

    public func withTintColor(_ color: UIColor) -> UIImage {
        withTintColor(color, renderingMode: .automatic)
    }

    public func withTintColor(_ color: UIColor, renderingMode: RenderingMode) -> UIImage {
        guard let surface = GPU_CopySurfaceFromImage(cgImage.rawPointer) else { return self }
        defer { SDL_FreeSurface(surface) }

        let width = Int(surface.pointee.w)
        let height = Int(surface.pointee.h)
        let bytesPerPixel = Int(surface.pointee.format.pointee.BytesPerPixel)
        let pitch = Int(surface.pointee.pitch)
        guard let pixels = surface.pointee.pixels, bytesPerPixel == 4 else { return self }

        var tinted = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let pixel = pixels.load(fromByteOffset: y * pitch + x * bytesPerPixel, as: UInt32.self)
                var red: UInt8 = 0, green: UInt8 = 0, blue: UInt8 = 0, alpha: UInt8 = 0
                SDL_GetRGBA(pixel, surface.pointee.format, &red, &green, &blue, &alpha)
                let index = (y * width + x) * 4
                tinted[index] = color.redValue
                tinted[index + 1] = color.greenValue
                tinted[index + 2] = color.blueValue
                tinted[index + 3] = UInt8((UInt16(alpha) * UInt16(color.alphaValue) + 127) / 255)
            }
        }

        guard
            let image = CGImage(width: width, height: height)
        else { return self }
        tinted.withUnsafeBufferPointer { image.replacePixels(with: $0.baseAddress!, bytesPerPixel: 4) }
        // Rebuilt from PNG data, which the image can decode again after Android loses the GL context.
        guard let pngData = image.pngData(), let recoverableImage = CGImage(pngData) else { return UIImage(cgImage: image, scale: scale) }
        return UIImage(cgImage: recoverableImage, scale: scale)
    }
}

private extension String {
    #if os(macOS)
    func pathAndExtension() -> (pathWithoutExtension: String, fileExtension: String) {
        let path = self.asAbsolutePath()
        let pathExtension = (path as NSString).pathExtension
        let pathWithoutExtension = (path as NSString).deletingPathExtension
        return (pathWithoutExtension, pathExtension.isEmpty ? "" : "." + pathExtension)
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

        return (String(result.1), String(result.2 ?? ""))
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
