/// What a seek does with a decoded video frame.
enum SeekFrameUse: Equatable {
    /// The frame is the seek's own. It is shown and ends the seek.
    case showAndEndSeek
    /// The frame lies between the one on screen and the seek's target, so showing it moves the picture toward it.
    case showOnTheWay
    case drop
}

/// What a seek to `target`, which may end up to `tolerance` before it, does with the frame at `frame`.
///
/// `shownFrame` is the time of the frame on screen, if there is one. Frames come in presentation order.
func seekFrameUse(frame: Int64, shownFrame: Int64?, target: Int64, tolerance: Int64) -> SeekFrameUse {
    if frame >= target.saturatingSubtracting(tolerance) {
        return .showAndEndSeek
    }

    if let shownFrame, frame > shownFrame {
        return .showOnTheWay
    }

    return .drop
}
