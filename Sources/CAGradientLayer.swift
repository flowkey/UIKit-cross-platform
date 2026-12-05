open class CAGradientLayer: CALayer {
    public var colors: [CGColor] = [] {
        didSet {
            _colors = colors.map {
                SIMD4<Float>(
                    x: Float($0.redValue) / 255,
                    y: Float($0.greenValue) / 255,
                    z: Float($0.blueValue) / 255,
                    w: Float($0.alphaValue) / 255
                )
            }
            setNeedsDisplay()
        }
    }

    private var _colors: [SIMD4<Float>] = []

    public var locations: [Float] = [] {
        didSet { setNeedsDisplay() }
    }

    public var startPoint = CGPoint(x: 0.5, y: 0.0) {
        didSet { setNeedsDisplay() }
    }

    public var endPoint = CGPoint(x: 0.5, y: 1.0) {
        didSet { setNeedsDisplay() }
    }

    // Draws the gradient into `contents` on the GPU, cached until the gradient changes.
    @_optimize(speed)
    override open func display() {
        super.display()

        if bounds.width.isZero || bounds.height.isZero { return }

        if locations.count < colors.count {
            if colors.count == 1 {
                backgroundColor = colors[0]
                colors = []
                locations = []
            } else {
                locations = colors.indices.map { Float($0) / Float(colors.count - 1) }
            }
        }

        if colors.isEmpty {
            contents = nil
            return
        }

        guard let renderer = UIScreen.main.renderer else {
            return
        }

        let pixelWidth = Int(bounds.width * contentsScale)
        let pixelHeight = Int(bounds.height * contentsScale)
        guard pixelWidth > 0, pixelHeight > 0 else { return }

        let image: CGImage
        if let existing = contents, existing.width == pixelWidth, existing.height == pixelHeight {
            image = existing
        } else {
            guard let newImage = CGImage(width: pixelWidth, height: pixelHeight) else { return }
            image = newImage
        }

        renderer.drawIntoTexture(image) {
            // `locations` are already normalized to `colors.count` above.
            renderer.fillGradient(
                CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight),
                startPoint: startPoint,
                endPoint: endPoint,
                colors: _colors,
                locations: locations
            )
        }

        contents = image
    }
}
