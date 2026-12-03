import Testing
@testable import UIKit

struct VideoPlacementTests {
    private let bounds = CGRect(x: 10, y: 20, width: 200, height: 100)

    @Test func resizeStretchesTheWholeVideo() {
        let placement = AVLayerVideoGravity.resize.placement(ofVideoAspect: 1, in: bounds)
        #expect(placement.destination == bounds)
        #expect(placement.textureRect == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func aspectFitCentersANarrowVideoBetweenBars() {
        let placement = AVLayerVideoGravity.resizeAspect.placement(ofVideoAspect: 1, in: bounds)
        #expect(placement.destination == CGRect(x: 60, y: 20, width: 100, height: 100))
        #expect(placement.textureRect == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func aspectFitCentersAWideVideoBetweenBars() {
        let placement = AVLayerVideoGravity.resizeAspect.placement(ofVideoAspect: 4, in: bounds)
        #expect(placement.destination == CGRect(x: 10, y: 45, width: 200, height: 50))
    }

    @Test func aspectFillCropsAWideVideosSides() {
        let placement = AVLayerVideoGravity.resizeAspectFill.placement(ofVideoAspect: 4, in: bounds)
        #expect(placement.destination == bounds)
        #expect(placement.textureRect == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
    }

    @Test func aspectFillCropsANarrowVideosTopAndBottom() {
        let placement = AVLayerVideoGravity.resizeAspectFill.placement(ofVideoAspect: 1, in: bounds)
        #expect(placement.textureRect == CGRect(x: 0, y: 0.25, width: 1, height: 0.5))
    }
}
