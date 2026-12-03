extension FixedWidthInteger {
    /// `value` without its fraction, clamped to the integer's range, and zero for NaN.
    ///
    /// Layer geometry, font sizes and pixel counts can be infinite or out of range, and `init(_:)` traps on those.
    init<Value: BinaryFloatingPoint>(clamping value: Value) {
        if value.isNaN {
            self = 0
        } else if value >= Value(Self.max) {
            self = .max
        } else if value <= Value(Self.min) {
            self = .min
        } else {
            self = Self(value)
        }
    }
}
