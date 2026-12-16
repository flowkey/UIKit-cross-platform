public struct CGVector: Hashable, Sendable {
    public var dx: CGFloat = 0
    public var dy: CGFloat = 0

    public init() {}

    public init(dx: CGFloat, dy: CGFloat) {
        self.dx = dx; self.dy = dy
    }

    public static let zero = CGVector()
}
