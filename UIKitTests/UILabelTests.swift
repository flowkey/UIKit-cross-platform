import Testing
@testable import UIKit

@MainActor
struct UILabelTests {
    private let textTooWideForLabel = "Ready to play along"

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
        let shrunk = try drawnSize(of: textTooWideForLabel) { $0.adjustsFontSizeToFitWidth = true }

        #expect(shrunk.height < truncated.height * 0.6)
        #expect(shrunk.width <= 100 * UIScreen.main.scale)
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

    @Test(arguments: ["Ready", "Play!", "Bereit", "Jouez !", "Внимание", "Играйте!"])
    func shrunkTextFitsWithoutEllipsis(text: String) throws {
        for (width, fontSize): (CGFloat, CGFloat) in [(58.69, 48), (94.75, 64)] {
            let label = UILabel(frame: CGRect(x: 0, y: 0, width: width, height: width))
            label.font = .systemFont(ofSize: fontSize, weight: .bold)
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.01

            let renderer = try #require(label.font(fitting: text).fontRenderer)
            let wrapLength = (width * UIScreen.main.scale).rounded(.up)
            #expect(renderer.truncateTextIfNeeded(text, wrapLength: wrapLength) == text)
        }
    }
}
