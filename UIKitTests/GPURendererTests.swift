import XCTest
@testable import UIKit

/// A device that keeps the frames it is given.
@MainActor
private final class RecordingDevice: GPUDevice {
    final class Texture: GPUTexture {
        let width: Int
        let height: Int
        let format: GPUTextureFormat
        let mipLevelCount = 1

        init(width: Int, height: Int, format: GPUTextureFormat) {
            self.width = width
            self.height = height
            self.format = format
        }
    }

    let maxTextureSize = 4096
    var screenPixelSize: (width: Int, height: Int)? = (200, 100)
    var frames: [GPUFrame] = []

    func makeTexture(
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        mipmapped: Bool,
        isRenderTarget: Bool,
        pixels: UnsafeRawBufferPointer?,
        bytesPerRow: Int
    ) -> GPUTexture? {
        Texture(width: width, height: height, format: format)
    }

    func replacePixels(of texture: GPUTexture, with pixels: UnsafeRawBufferPointer, bytesPerRow: Int) {}
    func mipmappedCopy(of texture: GPUTexture) -> GPUTexture? { texture }
    func readPixels(of texture: GPUTexture) -> [UInt8]? { nil }
    func freeReleasedResources() {}

    func draw(_ frame: GPUFrame) -> Bool {
        frames.append(frame)
        return true
    }
}

@MainActor
final class GPURendererTests: XCTestCase {
    private lazy var device = RecordingDevice()
    lazy var renderer = GPURenderer(device: device)

    /// The screen is 100 x 50 points at 2 pixels a point.
    func recordFrame(_ body: () -> Void) throws -> GPUFrame {
        XCTAssertTrue(renderer.beginFrame(pointSize: CGSize(width: 100, height: 50)))
        body()
        XCTAssertTrue(renderer.endFrame())
        return try XCTUnwrap(device.frames.last)
    }

    func testPointsMapOntoClipSpaceWithYUp() throws {
        let frame = try recordFrame {
            renderer.transform = CATransform3DMakeTranslation(25, 0, 0)
            renderer.fill(CGRect(x: 0, y: 0, width: 50, height: 25), with: .red, cornerRadius: 0, maskedCorners: .all)
        }

        let positions = frame.vertices.map { SIMD2($0.position.x, $0.position.y) }

        // The top left point is (25, 0) and the bottom right one (75, 25).
        XCTAssertEqual(positions.first, SIMD2(-0.5, 1))
        XCTAssertEqual(positions.last, SIMD2(0.5, 0))
        XCTAssertEqual(frame.vertices.first?.color, SIMD4(1, 0, 0, 1))
    }

    func testOnlyAnOpaqueSolidRectangleCollapsesTheQuadsItCoversEntirely() throws {
        let covered = CGRect(x: 10, y: 10, width: 20, height: 10)
        let opaque = try recordFrame {
            renderer.fill(covered, with: .red, cornerRadius: 0, maskedCorners: .all)
            renderer.fill(CGRect(x: 40, y: 0, width: 20, height: 10), with: .red, cornerRadius: 0, maskedCorners: .all)
            renderer.fill(CGRect(x: 0, y: 0, width: 50, height: 25), with: .blue, cornerRadius: 0, maskedCorners: .all)
        }

        XCTAssertTrue(isCollapsed(opaque, quad: 0))
        XCTAssertFalse(isCollapsed(opaque, quad: 1), "partly covered")
        XCTAssertFalse(isCollapsed(opaque, quad: 2), "the cover itself")

        let coverRect = CGRect(x: 0, y: 0, width: 50, height: 25)
        let translucentBlue = UIColor.blue.withAlphaComponent(0.5)
        let coversThatCollapseNothing = [
            { self.renderer.fill(coverRect, with: translucentBlue, cornerRadius: 0, maskedCorners: .all) },
            { self.renderer.fill(coverRect, with: .blue, cornerRadius: 4, maskedCorners: .all) },
            {
                self.renderer.clippingRect = CGRect(x: 0, y: 0, width: 20, height: 25)
                self.renderer.fill(coverRect, with: .blue, cornerRadius: 0, maskedCorners: .all)
            },
        ]

        for cover in coversThatCollapseNothing {
            let frame = try recordFrame {
                renderer.clippingRect = nil
                renderer.fill(covered, with: .red, cornerRadius: 0, maskedCorners: .all)
                cover()
            }

            XCTAssertFalse(isCollapsed(frame, quad: 0))
        }
    }

    func testASolidFillIsCutBackToWhatALaterOpaqueRectangleLeavesUncovered() throws {
        // The cover starts at 12.25 points, halfway into pixel row 24, so that row stays drawn.
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 10, width: 100, height: 40), with: .red, cornerRadius: 0, maskedCorners: .all)
            renderer.fill(
                CGRect(x: 0, y: 12.25, width: 100, height: 37.75),
                with: .blue,
                cornerRadius: 0,
                maskedCorners: .all
            )
        }

        let edges = Set(frame.vertices[0 ..< 6].map(\.position.y))
        XCTAssertEqual(edges.max(), 1 - 20.0 / 50, "the top edge stays")
        XCTAssertEqual(edges.min(), 1 - 25.0 / 50, "cut back to the first row the cover fills")
    }

    func testACoverWhoseEdgeMissesAPixelBoundaryByARoundingErrorStillCovers() throws {
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 10, width: 100, height: 40), with: .red, cornerRadius: 0, maskedCorners: .all)
            renderer.fill(
                CGRect(x: 0, y: 10, width: 99.999, height: 40),
                with: .blue,
                cornerRadius: 0,
                maskedCorners: .all
            )
        }

        XCTAssertTrue(isCollapsed(frame, quad: 0))
    }

    private func isCollapsed(_ frame: GPUFrame, quad: Int) -> Bool {
        Set(frame.vertices[quad * 6 ..< quad * 6 + 6].map(\.position)).count == 1
    }

    func testDrawsWithTheSameStateShareABatchAndAClipStartsANewOne() throws {
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0, maskedCorners: .all)
            renderer.fill(CGRect(x: 20, y: 0, width: 10, height: 10), with: .blue, cornerRadius: 0, maskedCorners: .all)
            renderer.clippingRect = CGRect(x: 10, y: 5, width: 20, height: 10)
            renderer.fill(CGRect(x: 40, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0, maskedCorners: .all)
        }

        let batches = try XCTUnwrap(frame.passes.last?.batches)
        XCTAssertEqual(batches.count, 2)
        XCTAssertEqual(batches[0].vertexCount, 12)
        XCTAssertNil(batches[0].scissor)
        XCTAssertEqual(batches[1].scissor, GPUPixelRect(x: 20, y: 10, width: 40, height: 20))
    }
}
