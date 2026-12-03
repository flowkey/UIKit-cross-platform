import XCTest
@testable import UIKit

final class ClampingTests: XCTestCase {
    func testFloatingPointValuesOutsideTheRangeClampToItsEnds() {
        XCTAssertEqual(Int32(clamping: 12.7), 12)
        XCTAssertEqual(Int32(clamping: -12.7), -12)
        XCTAssertEqual(Int32(clamping: CGFloat.infinity), .max)
        XCTAssertEqual(Int32(clamping: -CGFloat.infinity), .min)
        XCTAssertEqual(Int32(clamping: 1e12), .max)
        XCTAssertEqual(Int(clamping: Float.greatestFiniteMagnitude), .max)
        XCTAssertEqual(UInt32(clamping: -1.0), 0)
        XCTAssertEqual(Int(clamping: CGFloat.nan), 0)
    }

    func testRowsFitOnlyWhenTheBufferHoldsAllOfThem() {
        let bytes = [UInt8](repeating: 0, count: 12)
        bytes.withUnsafeBytes {
            XCTAssertTrue($0.holdsRows(3, bytesPerRow: 4, packedBytesPerRow: 4))
            XCTAssertFalse($0.holdsRows(4, bytesPerRow: 4, packedBytesPerRow: 4))
            XCTAssertFalse($0.holdsRows(3, bytesPerRow: 4, packedBytesPerRow: 8), "rows overlap")
            XCTAssertFalse($0.holdsRows(2, bytesPerRow: .max, packedBytesPerRow: 4), "overflows")
            XCTAssertFalse($0.holdsRows(-1, bytesPerRow: 4, packedBytesPerRow: 4))
        }
    }

    func testAnImageByteCountIsNilWhenItOverflowsOrAFactorIsNotPositive() {
        XCTAssertEqual(CGImage.byteCount(width: 3, height: 2, bytesPerPixel: 4), 24)
        XCTAssertNil(CGImage.byteCount(width: .max, height: 2, bytesPerPixel: 4))
        XCTAssertNil(CGImage.byteCount(width: 3, height: -2, bytesPerPixel: 4))
        XCTAssertNil(CGImage.byteCount(width: 3, height: 2, bytesPerPixel: 0))
    }
}
