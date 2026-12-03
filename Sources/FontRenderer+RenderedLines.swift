extension FontRenderer {
    /// A single line of `text`, rendered once and kept while it is among the lines rendered lately.
    ///
    /// Labels often show the same few strings over and over, and each render makes a new GPU texture.
    func render(_ text: String, color: UIColor) -> CGImage? {
        let key = RenderedLine(text: text, color: color)
        if let image = renderedLines[key] {
            return image
        }

        let image = renderUncached(text, color: color)
        if renderedLines.count >= Self.renderedLineLimit {
            renderedLines.removeAll()
        }

        renderedLines[key] = image
        return image
    }

    static let renderedLineLimit = 64

    struct RenderedLine: Hashable {
        let text: String
        let color: UIColor
    }
}
