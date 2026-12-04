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

/// The last sync sample a decoder at `decodedUpTo` would pass on its way to `target`, if it would pass one.
///
/// `syncSampleRead` is the last such sync sample among the samples read so far, which end at `knownUpTo`. Past those
/// the sync samples are expected every `syncSampleInterval` after `lastSyncSample`, or anywhere while that isn't known.
func syncSampleOnTheWay(
    to target: Int64,
    from decodedUpTo: Int64,
    syncSampleRead: Int64?,
    knownUpTo: Int64,
    lastSyncSample: Int64?,
    syncSampleInterval: Int64?
) -> Int64? {
    if target <= knownUpTo {
        return syncSampleRead
    }

    guard let lastSyncSample, let syncSampleInterval, syncSampleInterval > 0 else {
        return target
    }

    let intervalsToTarget = max(target.saturatingSubtracting(lastSyncSample), 0) / syncSampleInterval
    let distanceToExpected = intervalsToTarget.saturatingMultiplied(by: syncSampleInterval)
    let expectedSyncSample = lastSyncSample.saturatingAdding(distanceToExpected)
    return expectedSyncSample > decodedUpTo ? max(expectedSyncSample, syncSampleRead ?? .min) : syncSampleRead
}

/// Whether a video decoder at `decodedUpTo` decodes on to `target` rather than restart at the sync sample before it.
///
/// A restart costs a flush and reading again, about as long as decoding half a second. Decoding on is quicker while
/// the last sync sample on the way, `syncSample`, is less than that ahead.
func decodesOn(to target: Int64, from decodedUpTo: Int64, syncSample: Int64?) -> Bool {
    if target < decodedUpTo {
        return false
    }

    guard let syncSample else {
        return true
    }

    return syncSample.saturatingSubtracting(decodedUpTo) < 500_000
}

/// Whether a seek that restarts decoding waits for the seek in flight.
///
/// It waits until that one shows a frame, its own or one on the way, but at most a second. Decoding a GOP of 1080p
/// takes about half of that on a MediaTek tablet, and a restart before then throws that work away.
/// A steady scrub then keeps showing frames, each toward the newest target.
func restartWaits(seekInFlightHasShownFrame: Bool, nanosecondsInFlight: Int64) -> Bool {
    !seekInFlightHasShownFrame && nanosecondsInFlight < 1_000_000_000
}
