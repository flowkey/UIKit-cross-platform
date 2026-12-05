/// Whether an H.264 sample holds a picture no other picture refers to, which a decoder may skip.
///
/// The sample's NAL units start with start codes, as Android's extractors hand them to the decoder. A sample without
/// one is kept, since a 4-byte unit length can look like a start code. Its first slice decides: a non-IDR slice whose
/// `nal_ref_idc` is 0 is never used as a reference.
func isDisposableH264Sample(_ bytes: [UInt8]) -> Bool {
    guard bytes.starts(with: [0, 0, 0, 1]) else {
        return false
    }

    var headerIndex = nextNALHeaderAfterStartCode(in: bytes, from: 0)
    while let index = headerIndex, index < bytes.count {
        let header = bytes[index]
        let unitType = header & 0x1F
        let isSlice = unitType >= 1 && unitType <= 5
        if isSlice {
            let isReferenced = header >> 5 & 0x3 != 0
            return unitType == 1 && !isReferenced
        }

        headerIndex = nextNALHeaderAfterStartCode(in: bytes, from: index)
    }

    return false
}

/// The index of the NAL header after the next 3-byte start code at or after `start`.
private func nextNALHeaderAfterStartCode(in bytes: [UInt8], from start: Int) -> Int? {
    var index = start
    while index + 3 < bytes.count {
        if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
            return index + 3
        }

        index += 1
    }

    return nil
}
