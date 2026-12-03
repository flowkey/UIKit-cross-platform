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
    private var device: RecordingDevice!
    private var renderer: GPURenderer!

    override func setUp() async throws {
        device = RecordingDevice()
        renderer = GPURenderer(device: device)
    }

    /// The screen is 100 x 50 points at 2 pixels a point.
    private func recordFrame(_ body: () -> Void) throws -> GPUFrame {
        XCTAssertTrue(renderer.beginFrame(pointSize: CGSize(width: 100, height: 50)))
        body()
        XCTAssertTrue(renderer.endFrame())
        return try XCTUnwrap(device.frames.last)
    }

    func testPointsMapOntoClipSpaceWithYUp() throws {
        let frame = try recordFrame {
            renderer.transform = CATransform3DMakeTranslation(25, 0, 0)
            renderer.fill(CGRect(x: 0, y: 0, width: 50, height: 25), with: .red, cornerRadius: 0)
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
            renderer.fill(covered, with: .red, cornerRadius: 0)
            renderer.fill(CGRect(x: 40, y: 0, width: 20, height: 10), with: .red, cornerRadius: 0)
            renderer.fill(CGRect(x: 0, y: 0, width: 50, height: 25), with: .blue, cornerRadius: 0)
        }

        XCTAssertTrue(isCollapsed(opaque, quad: 0))
        XCTAssertFalse(isCollapsed(opaque, quad: 1), "partly covered")
        XCTAssertFalse(isCollapsed(opaque, quad: 2), "the cover itself")

        let coverRect = CGRect(x: 0, y: 0, width: 50, height: 25)
        let translucentBlue = UIColor.blue.withAlphaComponent(0.5)
        let coversThatCollapseNothing = [
            { self.renderer.fill(coverRect, with: translucentBlue, cornerRadius: 0) },
            { self.renderer.fill(coverRect, with: .blue, cornerRadius: 4) },
            {
                self.renderer.clippingRect = CGRect(x: 0, y: 0, width: 20, height: 25)
                self.renderer.fill(coverRect, with: .blue, cornerRadius: 0)
            },
        ]

        for cover in coversThatCollapseNothing {
            let frame = try recordFrame {
                renderer.clippingRect = nil
                renderer.fill(covered, with: .red, cornerRadius: 0)
                cover()
            }

            XCTAssertFalse(isCollapsed(frame, quad: 0))
        }
    }

    func testASolidFillIsCutBackToWhatALaterOpaqueRectangleLeavesUncovered() throws {
        // The cover starts at 12.25 points, halfway into pixel row 24, so that row stays drawn.
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 10, width: 100, height: 40), with: .red, cornerRadius: 0)
            renderer.fill(CGRect(x: 0, y: 12.25, width: 100, height: 37.75), with: .blue, cornerRadius: 0)
        }

        let edges = Set(frame.vertices[0 ..< 6].map(\.position.y))
        XCTAssertEqual(edges.max(), 1 - 20.0 / 50, "the top edge stays")
        XCTAssertEqual(edges.min(), 1 - 25.0 / 50, "cut back to the first row the cover fills")
    }

    func testACoverWhoseEdgeMissesAPixelBoundaryByARoundingErrorStillCovers() throws {
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 10, width: 100, height: 40), with: .red, cornerRadius: 0)
            renderer.fill(CGRect(x: 0, y: 10, width: 99.999, height: 40), with: .blue, cornerRadius: 0)
        }

        XCTAssertTrue(isCollapsed(frame, quad: 0))
    }

    private func isCollapsed(_ frame: GPUFrame, quad: Int) -> Bool {
        Set(frame.vertices[quad * 6 ..< quad * 6 + 6].map(\.position)).count == 1
    }

    func testDrawsWithTheSameStateShareABatchAndAClipStartsANewOne() throws {
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0)
            renderer.fill(CGRect(x: 20, y: 0, width: 10, height: 10), with: .blue, cornerRadius: 0)
            renderer.clippingRect = CGRect(x: 10, y: 5, width: 20, height: 10)
            renderer.fill(CGRect(x: 40, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0)
        }

        let batches = try XCTUnwrap(frame.passes.last?.batches)
        XCTAssertEqual(batches.count, 2)
        XCTAssertEqual(batches[0].vertexCount, 12)
        XCTAssertNil(batches[0].scissor)
        XCTAssertEqual(batches[1].scissor, GPUPixelRect(x: 20, y: 10, width: 40, height: 20))
    }

    func testAGroupIsDrawnOffscreenBeforeTheScreenAndCompositedOnce() throws {
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0)
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .blue, cornerRadius: 0)
            renderer.endOffscreenGroup(opacity: 0.5)
        }

        XCTAssertEqual(frame.passes.count, 2)
        XCTAssertNil(frame.passes.last?.target)

        let group = try XCTUnwrap(frame.passes.first?.target)
        XCTAssertEqual(group.width, 200)

        let composite = try XCTUnwrap(frame.passes.last?.batches.last)
        XCTAssertTrue(composite.texture === group)
        XCTAssertEqual(frame.vertices[composite.firstVertex].color.w, 0.5)
    }

    func testAGroupClearsAndCompositesOnlyThePixelsItDrawsInto() throws {
        let frame = try recordFrame {
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.fill(CGRect(x: 10, y: 5, width: 20, height: 10), with: .blue, cornerRadius: 0)
            renderer.endOffscreenGroup(opacity: 0.5)
        }

        XCTAssertEqual(frame.passes.first?.area, GPUPixelRect(x: 20, y: 10, width: 40, height: 20))

        let composite = try XCTUnwrap(frame.passes.last?.batches.last)
        let topLeft = frame.vertices[composite.firstVertex]
        let bottomRight = frame.vertices[composite.firstVertex + 5]
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.x, topLeft.localAndTexture.y), SIMD2(10, 5))
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.z, topLeft.localAndTexture.w), SIMD2(0.1, 0.1))
        XCTAssertEqual(SIMD2(bottomRight.localAndTexture.z, bottomRight.localAndTexture.w), SIMD2(0.3, 0.3))
    }

    func testAClippedGroupIsCompositedThroughTheClipInLayerCoordinatesSamplingAtTargetPixels() throws {
        let frame = try recordFrame {
            renderer.transform = CATransform3DMakeTranslation(20, 10, 0)
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.fill(CGRect(x: -10, y: -10, width: 60, height: 40), with: .blue, cornerRadius: 0)

            let clip = GPUGroupClip(
                rect: CGRect(x: 0, y: 0, width: 40, height: 20),
                roundedRect: CGRect(x: 0, y: 0, width: 40, height: 20),
                cornerRadius: 8,
                maskedCorners: .all,
                mask: nil
            )

            renderer.endOffscreenGroup(opacity: 1, clip: clip)
        }

        let composite = try XCTUnwrap(frame.passes.last?.batches.last)
        XCTAssertEqual(composite.vertexCount, 6)

        let topLeft = frame.vertices[composite.firstVertex]
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.x, topLeft.localAndTexture.y), SIMD2(0, 0))
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.z, topLeft.localAndTexture.w), SIMD2(1 / 200, 1 / 100))
        XCTAssertEqual(SIMD2(topLeft.position.x, topLeft.position.y), SIMD2(-0.6, 0.6))

        let mode = GPUDrawMode(rawValue: Int(topLeft.shape.w))
        XCTAssertEqual(mode, [.textured, .premultipliedTexture, .sampledAtTargetPixel, .roundedClip])
        XCTAssertEqual(topLeft.shapeRect, SIMD4(0, 0, 40, 20))
        XCTAssertEqual(topLeft.shape.x, 8)
    }

    func testAGroupThatDrawsNothingAddsNoPass() throws {
        let frame = try recordFrame {
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.endOffscreenGroup(opacity: 0.5)
        }

        XCTAssertEqual(frame.passes.count, 1)
        XCTAssertNil(frame.passes.first?.target)
    }

    func testAGradientIsCoveredByBandsWithTheStopColorsAtTheirLocations() throws {
        let red = SIMD4<Float>(1, 0, 0, 1)
        let blue = SIMD4<Float>(0, 0, 1, 1)
        let frame = try recordFrame {
            renderer.fillGradient(
                CGRect(x: 0, y: 0, width: 100, height: 50),
                startPoint: CGPoint(x: 0, y: 0.5),
                endPoint: CGPoint(x: 1, y: 0.5),
                colors: [red, blue],
                locations: [0.25, 0.75]
            )
        }

        var area: Float = 0
        for triangle in stride(from: 0, to: frame.vertices.count, by: 3) {
            let vertices = frame.vertices[triangle ..< triangle + 3]
            let first = frame.vertices[triangle].localAndTexture
            let second = frame.vertices[triangle + 1].localAndTexture
            let third = frame.vertices[triangle + 2].localAndTexture
            area += abs((second.x - first.x) * (third.y - first.y) - (third.x - first.x) * (second.y - first.y)) / 2

            for vertex in vertices {
                let x = vertex.localAndTexture.x
                if x <= 25 {
                    XCTAssertEqual(vertex.color, red)
                }
                if x >= 75 {
                    XCTAssertEqual(vertex.color, blue)
                }
                if x == 50 {
                    XCTAssertEqual(vertex.color, SIMD4(0.5, 0, 0.5, 1))
                }
            }
        }

        XCTAssertEqual(area, 100 * 50, accuracy: 0.01)
    }

    func testSnappingPutsTranslatedEdgesOnDevicePixels() throws {
        _ = try recordFrame {
            renderer.transform = CATransform3DMakeTranslation(0.3, 0, 0)
            let snapped = renderer.pixelSnapped(CGRect(x: 1, y: 0, width: 10, height: 10))

            // The left edge at 1.3 points is 2.6 pixels, so it lands on pixel 3, which is 1.5 points on screen.
            XCTAssertEqual(snapped.minX + 0.3, 1.5, accuracy: 0.0001)
        }
    }
}
