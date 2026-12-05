extension UIColor {
    /// Red, green, blue and alpha, 0...1, not premultiplied.
    var straightColor: SIMD4<Float> {
        SIMD4(
            redValue.toNormalisedFloat(),
            greenValue.toNormalisedFloat(),
            blueValue.toNormalisedFloat(),
            alphaValue.toNormalisedFloat()
        )
    }
}
