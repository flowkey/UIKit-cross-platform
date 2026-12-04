import Testing
@testable import UIKit

struct H264SamplesTests {
    private let accessUnitDelimiter: [UInt8] = [0x09, 0xF0]
    private let supplementalInformation: [UInt8] = [0x06, 0x05, 0x01, 0x00]

    /// A B-frame no picture refers to has `nal_ref_idc` 0 in its slices.
    @Test func aNonReferenceSliceIsDisposable() {
        let sample = [0, 0, 0, 1] + accessUnitDelimiter + [0, 0, 1] + supplementalInformation + [0, 0, 1, 0x01, 0x9E]
        #expect(isDisposableH264Sample(sample))
    }

    /// A B-frame of a pyramid, which other B-frames refer to, has a nonzero `nal_ref_idc`.
    @Test func aReferenceSliceIsKept() {
        let sample = [0, 0, 0, 1] + accessUnitDelimiter + [0, 0, 1, 0x21, 0x9E]
        #expect(!isDisposableH264Sample(sample))
    }

    @Test func anIDRSliceIsKept() {
        #expect(!isDisposableH264Sample([0, 0, 0, 1, 0x65, 0x88, 0x84]))
    }

    /// A 4-byte unit length of 256 to 511 starts like a start code, so a sample without a 4-byte start code is kept.
    @Test func aLengthPrefixedReferenceSliceIsKept() {
        let referencedSlice: [UInt8] = [0x41] + [UInt8](repeating: 0x9E, count: 256)
        #expect(!isDisposableH264Sample([0, 0, 1, 1] + referencedSlice))
    }

    @Test func aSampleWithoutASliceIsKept() {
        #expect(!isDisposableH264Sample([]))
        #expect(!isDisposableH264Sample([0, 0, 0, 1] + accessUnitDelimiter))
        #expect(!isDisposableH264Sample([0, 0, 0, 200]))
    }
}
