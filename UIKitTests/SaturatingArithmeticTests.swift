import Testing
@testable import UIKit

struct SaturatingArithmeticTests {
    @Test func convertsDoublesInRangeTowardZero() {
        #expect(Int64(saturating: 2.9) == 2)
        #expect(Int64(saturating: -2.9) == -2)
    }

    @Test func clampsDoublesOutOfRange() {
        #expect(Int64(saturating: .nan) == 0)
        #expect(Int64(saturating: .infinity) == .max)
        #expect(Int64(saturating: -.infinity) == .min)

        #expect(Int64(saturating: 9.3e18) == .max)
        #expect(Int32(saturating: -3e9) == .min)
        #expect(UInt32(saturating: -1) == 0)
    }

    @Test func addsAndSubtractsUpToTheBounds() {
        #expect(Int64(40).saturatingAdding(2) == 42)
        #expect(Int64.max.saturatingAdding(1) == .max)
        #expect(Int64.min.saturatingAdding(-1) == .min)

        #expect(Int64(40).saturatingSubtracting(-2) == 42)
        #expect(Int64.min.saturatingSubtracting(1) == .min)
        #expect(Int64.max.saturatingSubtracting(-1) == .max)
    }

    @Test func multipliesUpToTheBounds() {
        #expect(Int64(21).saturatingMultiplied(by: 2) == 42)
        #expect(Int64.max.saturatingMultiplied(by: 2) == .max)
        #expect(Int64.min.saturatingMultiplied(by: -1) == .max)
        #expect(Int64.max.saturatingMultiplied(by: -2) == .min)
    }
}
