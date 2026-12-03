import Testing
@testable import UIKit

struct CropRectTests {
    private let wholeImage = CropRect(left: 0, top: 0, right: 1920, bottom: 1088)

    @Test func aCropThatFitsIsThePicture() {
        let crop = CropRect(left: 0, top: 0, right: 1920, bottom: 1080)
        #expect(CropRect.picture(croppedTo: crop, width: 1920, height: 1088) == crop)
    }

    @Test(arguments: [
        CropRect(left: -1, top: 0, right: 100, bottom: 100),
        CropRect(left: 0, top: 0, right: 1921, bottom: 100),
        CropRect(left: 50, top: 0, right: 50, bottom: 100),
        CropRect(left: 0, top: 200, right: 100, bottom: 100),
        CropRect(left: 0, top: 0, right: 100, bottom: 1089),
    ])
    func aCropThatDoesntFitShowsTheWholeImage(crop: CropRect) {
        #expect(CropRect.picture(croppedTo: crop, width: 1920, height: 1088) == wholeImage)
    }

    @Test func noCropShowsTheWholeImage() {
        #expect(CropRect.picture(croppedTo: nil, width: 1920, height: 1088) == wholeImage)
    }
}
