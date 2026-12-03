/// Whether an H.264 sample holds a picture no other picture refers to, which a decoder may skip.
///
/// The sample's NAL units start with start codes or with 4-byte lengths. Its first slice decides: a non-IDR slice
/// whose `nal_ref_idc` is 0 is never used as a reference.
func isDisposableH264Sample(_ bytes: [UInt8]) -> Bool {
    let hasStartCodes = bytes.starts(with: [0, 0, 1]) || bytes.starts(with: [0, 0, 0, 1])
    var headerIndex = hasStartCodes ? nextNALHeaderAfterStartCode(in: bytes, from: 0) : 4
    while let index = headerIndex, index < bytes.count {
        let header = bytes[index]
        let unitType = header & 0x1F
        let isSlice = unitType >= 1 && unitType <= 5
        if isSlice {
            let isReferenced = header >> 5 & 0x3 != 0
            return unitType == 1 && !isReferenced
        }

        headerIndex = hasStartCodes
            ? nextNALHeaderAfterStartCode(in: bytes, from: index)
            : nextNALHeaderAfterLength(in: bytes, unitStart: index - 4)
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

/// The index of the NAL header of the unit after the one whose 4-byte length is at `unitStart`.
private func nextNALHeaderAfterLength(in bytes: [UInt8], unitStart: Int) -> Int? {
    if unitStart < 0 || unitStart + 4 > bytes.count {
        return nil
    }

    let length = bytes[unitStart ..< unitStart + 4].reduce(0) { $0 << 8 | Int($1) }
    let nextUnitStart = unitStart.addingReportingOverflow(4 + length)
    return nextUnitStart.overflow ? nil : nextUnitStart.partialValue + 4
}
