/// A rectangle of a decoded image in pixels, with its far edges exclusive, as `AImageCropRect` holds it.
struct CropRect: Equatable {
    var left: Int32
    var top: Int32
    var right: Int32
    var bottom: Int32

    /// The picture in an image of `width` by `height` pixels.
    ///
    /// It is `crop`, or all of the image when the decoder reports no crop that fits.
    static func picture(croppedTo crop: CropRect?, width: Int32, height: Int32) -> CropRect {
        guard let crop else {
            return CropRect(left: 0, top: 0, right: width, bottom: height)
        }

        let fitsWidth = 0 <= crop.left && crop.left < crop.right && crop.right <= width
        let fitsHeight = 0 <= crop.top && crop.top < crop.bottom && crop.bottom <= height
        return fitsWidth && fitsHeight ? crop : CropRect(left: 0, top: 0, right: width, bottom: height)
    }
}
