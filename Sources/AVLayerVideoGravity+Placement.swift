extension AVLayerVideoGravity {
    /// Where a video `videoAspect` times as wide as it is high is drawn in `bounds`, and the part of it shown.
    ///
    /// `textureRect` is in the video's unit square.
    func placement(
        ofVideoAspect videoAspect: CGFloat,
        in bounds: CGRect
    ) -> (destination: CGRect, textureRect: CGRect) {
        let boundsAspect = bounds.width / bounds.height
        var destination = bounds
        var textureRect = CGRect(x: 0, y: 0, width: 1, height: 1)

        switch self {
        case .resize: break

        case .resizeAspectFill:
            if videoAspect > boundsAspect {
                textureRect.size.width = boundsAspect / videoAspect
                textureRect.origin.x = (1 - textureRect.width) / 2
            } else {
                textureRect.size.height = videoAspect / boundsAspect
                textureRect.origin.y = (1 - textureRect.height) / 2
            }

        case .resizeAspect:
            if videoAspect > boundsAspect {
                destination.size.height = bounds.width / videoAspect
                destination.origin.y += (bounds.height - destination.height) / 2
            } else {
                destination.size.width = bounds.height * videoAspect
                destination.origin.x += (bounds.width - destination.width) / 2
            }
        }

        return (destination, textureRect)
    }
}
