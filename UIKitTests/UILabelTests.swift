import Testing
@testable import UIKit

@MainActor
struct UILabelTests {
    private let textTooWideForLabel = "The quick brown fox jumps"

    private func drawnSize(of text: String, configure: (UILabel) -> Void = { _ in }) throws -> CGSize {
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        label.font = .systemFont(ofSize: 48, weight: .bold)
        label.text = text
        configure(label)
        label.draw()
        let contents = try #require(label.layer.contents)
        return CGSize(width: CGFloat(contents.width), height: CGFloat(contents.height))
    }

    @Test func adjustingFontSizeShrinksTextTooWideForLabel() throws {
        let truncated = try drawnSize(of: textTooWideForLabel)
        let shrunk = try drawnSize(of: textTooWideForLabel) {
            $0.adjustsFontSizeToFitWidth = true
            $0.minimumScaleFactor = 0.01
        }

        #expect(shrunk.height < truncated.height * 0.6)
        #expect(shrunk.width <= 100 * UIScreen.main.scale)
    }

    @Test func fontKeepsItsSizeWithoutMinimumScaleFactor() throws {
        let truncated = try drawnSize(of: textTooWideForLabel)
        let adjusted = try drawnSize(of: textTooWideForLabel) { $0.adjustsFontSizeToFitWidth = true }

        #expect(adjusted == truncated)
    }

    @Test func fontShrinksNoFurtherThanMinimumScaleFactor() throws {
        let truncated = try drawnSize(of: textTooWideForLabel)
        let shrunk = try drawnSize(of: textTooWideForLabel) {
            $0.adjustsFontSizeToFitWidth = true
            $0.minimumScaleFactor = 0.9
        }

        #expect(shrunk.height > truncated.height * 0.85)
    }

    @Test func fittingTextKeepsFontSize() throws {
        let unadjusted = try drawnSize(of: "1")
        let adjusted = try drawnSize(of: "1") { $0.adjustsFontSizeToFitWidth = true }

        #expect(adjusted == unadjusted)
    }

    @Test func resizingBoundsRedrawsLabel() {
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        label.needsDisplay = false

        label.bounds = CGRect(x: 0, y: 0, width: 50, height: 100)

        #expect(label.needsDisplay)
    }

    @Test(arguments: ["Hello", "Hello!", "Grüße", "Bonjour !", "Привет", "Привет!"])
    func shrunkTextFitsWithoutEllipsis(text: String) throws {
        for (width, fontSize): (CGFloat, CGFloat) in [(58.69, 48), (94.75, 64), (181, 78)] {
            let label = UILabel(frame: CGRect(x: 0, y: 0, width: width, height: width))
            label.font = .systemFont(ofSize: fontSize, weight: .bold)
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.01

            let renderer = try #require(label.font(fitting: text).fontRenderer)
            let wrapLength = (width * UIScreen.main.scale).rounded(.up)
            #expect(renderer.truncateTextIfNeeded(text, wrapLength: wrapLength) == text)
        }
    }

    @Test func shrunkFontKeepsCascadeList() {
        let cascadeFontName = UIFont.systemFont(ofSize: 48).fontName
        let descriptor = UIFont.systemFont(ofSize: 48, weight: .bold).fontDescriptor
            .addingAttributes([.cascadeList: [UIFontDescriptor(fontAttributes: [.name: cascadeFontName])]])
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        label.font = UIFont(descriptor: descriptor, size: 48)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.01

        let fittedFont = label.font(fitting: textTooWideForLabel)

        #expect(fittedFont.pointSize < 48)
        #expect(fittedFont.fontDescriptor.cascadeList.map(\.fontName) == [cascadeFontName])
    }
}
