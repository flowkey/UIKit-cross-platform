/// Arithmetic that stops at the type's bounds instead of trapping.
///
/// Media times come from files, decoders and callers, so any of them may be out of range.
extension FixedWidthInteger {
    /// `value` rounded toward zero, or the nearest bound when it is out of range. NaN is 0.
    init(saturating value: Double) {
        if value.isNaN {
            self = 0
        } else if value >= Double(Self.max) {
            self = .max
        } else if value <= Double(Self.min) {
            self = .min
        } else {
            self.init(value)
        }
    }

    func saturatingAdding(_ other: Self) -> Self {
        let (sum, overflowed) = addingReportingOverflow(other)
        if !overflowed {
            return sum
        }

        return other > 0 ? .max : .min
    }

    func saturatingSubtracting(_ other: Self) -> Self {
        let (difference, overflowed) = subtractingReportingOverflow(other)
        if !overflowed {
            return difference
        }

        return other > 0 ? .min : .max
    }

    func saturatingMultiplied(by other: Self) -> Self {
        let (product, overflowed) = multipliedReportingOverflow(by: other)
        if !overflowed {
            return product
        }

        return (self < 0) == (other < 0) ? .max : .min
    }
}
