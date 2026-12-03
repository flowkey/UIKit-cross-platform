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

/// Whether a video decoder at `decodedUpTo` decodes on to `target` rather than restart at the sync sample before it.
///
/// Decoding on is quicker up to a second ahead. The decoder is already on its way to the target of a seek in flight,
/// so up to a second past that counts as near too.
func decodesOn(to target: Int64, from decodedUpTo: Int64, seekInFlight: Int64?) -> Bool {
    let plannedEnd = max(decodedUpTo, seekInFlight ?? decodedUpTo)
    return target >= decodedUpTo && target.saturatingSubtracting(plannedEnd) < 1_000_000
}

/// Whether a seek that restarts decoding waits for the seek in flight.
///
/// It waits until that one shows a frame, its own or one on the way, but at most a second. Decoding a GOP of 1080p
/// takes about half of that on a MediaTek tablet, and a restart before then throws that work away.
/// A steady scrub then keeps showing frames, each toward the newest target.
func restartWaits(seekInFlightHasShownFrame: Bool, nanosecondsInFlight: Int64) -> Bool {
    !seekInFlightHasShownFrame && nanosecondsInFlight < 1_000_000_000
}
