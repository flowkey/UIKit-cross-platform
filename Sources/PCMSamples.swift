/// The sample format of decoded PCM, as `AudioFormat`'s encoding constants number it.
enum PCMEncoding: Int {
    case int16 = 2
    case float = 4
}

/// Interleaved stereo float samples of `frames` of the decoded PCM at `pcm`.
///
/// `pcm` holds `channelCount` channels in `encoding`, at any alignment.
/// Mono plays on both sides, and channels after the second are dropped.
func stereoSamples(
    ofPCM pcm: UnsafeRawPointer,
    frames: Range<Int>,
    channelCount: Int,
    encoding: PCMEncoding
) -> [Float] {
    func sample(_ frame: Int, _ channel: Int) -> Float {
        let offset = frame * channelCount + min(channel, channelCount - 1)
        switch encoding {
        case .float: return pcm.loadUnaligned(fromByteOffset: offset * 4, as: Float.self)
        case .int16: return Float(pcm.loadUnaligned(fromByteOffset: offset * 2, as: Int16.self)) / 32768
        }
    }

    var stereo = [Float](repeating: 0, count: frames.count * 2)
    for frame in frames {
        stereo[(frame - frames.lowerBound) * 2] = sample(frame, 0)
        stereo[(frame - frames.lowerBound) * 2 + 1] = sample(frame, 1)
    }

    return stereo
}

/// Whether `byteCount` bytes at `offset`, as a decoder reports them, lie within its buffer of `capacity` bytes.
func decodedBytesFit(offset: Int, byteCount: Int, capacity: Int) -> Bool {
    offset >= 0 && byteCount >= 0 && offset.saturatingAdding(byteCount) <= capacity
}
