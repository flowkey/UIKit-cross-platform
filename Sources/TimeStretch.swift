/// Changes the speed of interleaved float audio without changing its pitch, by repeating or skipping whole pitch periods and
/// cross-fading across each seam: the speed change of Sonic (Bill Cox's library, which ExoPlayer and Android use), with pitch
/// periods found by the average magnitude difference function.
struct TimeStretch {
    let channelCount: Int
    let sampleRate: Int
    /// Output duration is input duration divided by `speed`.
    var speed: Double = 1

    private let minimumPeriod: Int
    private let maximumPeriod: Int
    /// The input one step needs: two of the longest periods.
    private let requiredFrames: Int
    /// Downsampling for the coarse period search.
    private let searchStep: Int
    private var input: [Float] = []
    /// Input frames copied through unchanged before the next period is repeated or skipped.
    private var framesToCopy = 0

    init(channelCount: Int, sampleRate: Int) {
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        minimumPeriod = sampleRate / 400
        maximumPeriod = sampleRate / 65
        requiredFrames = 2 * maximumPeriod
        searchStep = max(1, sampleRate / 4000)
    }

    /// Drops buffered input, as after a seek.
    mutating func reset() {
        input.removeAll(keepingCapacity: true)
        framesToCopy = 0
    }

    /// Appends `samples` (interleaved) and returns the output ready so far; up to two of the longest periods stay buffered.
    mutating func process(_ samples: UnsafeBufferPointer<Float>) -> [Float] {
        if abs(speed - 1) < 0.00001, input.isEmpty { return Array(samples) }
        input.append(contentsOf: samples)
        var output: [Float] = []
        let inputFrames = input.count / channelCount
        var position = 0
        while position + requiredFrames <= inputFrames {
            if abs(speed - 1) < 0.00001 {
                output.append(contentsOf: input[position * channelCount ..< inputFrames * channelCount])
                position = inputFrames
                break
            }
            if framesToCopy > 0 {
                let frames = min(framesToCopy, requiredFrames)
                output.append(contentsOf: input[position * channelCount ..< (position + frames) * channelCount])
                framesToCopy -= frames
                position += frames
                continue
            }
            let period = pitchPeriod(at: position)
            if speed > 1 {
                let newFrames: Int
                if speed >= 2 {
                    newFrames = Int(Double(period) / (speed - 1))
                } else {
                    newFrames = period
                    framesToCopy = Int(Double(period) * (2 - speed) / (speed - 1))
                }
                crossFade(frames: newFrames, from: position, to: position + period, into: &output)
                position += period + newFrames
            } else {
                let newFrames: Int
                if speed < 0.5 {
                    newFrames = Int(Double(period) * speed / (1 - speed))
                } else {
                    newFrames = period
                    framesToCopy = Int(Double(period) * (2 * speed - 1) / (1 - speed))
                }
                output.append(contentsOf: input[position * channelCount ..< (position + period) * channelCount])
                crossFade(frames: newFrames, from: position + period, to: position, into: &output)
                position += newFrames
            }
        }
        input.removeFirst(position * channelCount)
        return output
    }

    /// `frames` frames fading out the input at `fadingOut` while fading in the input at `fadingIn`.
    private func crossFade(frames: Int, from fadingOut: Int, to fadingIn: Int, into output: inout [Float]) {
        guard frames > 0 else { return }
        output.reserveCapacity(output.count + frames * channelCount)
        for frame in 0 ..< frames {
            let fadeIn = Float(frame) / Float(frames)
            for channel in 0 ..< channelCount {
                let out = input[(fadingOut + frame) * channelCount + channel]
                let into = input[(fadingIn + frame) * channelCount + channel]
                output.append(out * (1 - fadeIn) + into * fadeIn)
            }
        }
    }

    /// The pitch period at `position`: the lag between `minimumPeriod` and `maximumPeriod` frames with the smallest average
    /// difference, searched on a downsampled mono mix and refined at full rate.
    private func pitchPeriod(at position: Int) -> Int {
        func mono(_ frame: Int) -> Float {
            var sum: Float = 0
            for channel in 0 ..< channelCount { sum += input[frame * channelCount + channel] }
            return sum
        }
        let step = searchStep
        let coarseCount = requiredFrames / step
        var coarse = [Float](repeating: 0, count: coarseCount)
        for index in 0 ..< coarseCount {
            var sum: Float = 0
            for offset in 0 ..< step { sum += mono(position + index * step + offset) }
            coarse[index] = sum
        }
        let coarsePeriod = Self.bestPeriod(in: minimumPeriod / step ... maximumPeriod / step) { lag in
            var difference: Float = 0
            for index in 0 ..< lag { difference += abs(coarse[index] - coarse[index + lag]) }
            return difference
        }
        guard step > 1 else { return coarsePeriod }
        let lower = max(minimumPeriod, coarsePeriod * step - step)
        let upper = min(maximumPeriod, coarsePeriod * step + step)
        return Self.bestPeriod(in: lower ... upper) { lag in
            var difference: Float = 0
            for index in 0 ..< lag { difference += abs(mono(position + index) - mono(position + index + lag)) }
            return difference
        }
    }

    /// The lag in `lags` whose total difference per frame is smallest.
    private static func bestPeriod(in lags: ClosedRange<Int>, difference: (Int) -> Float) -> Int {
        var best = lags.lowerBound
        var bestDifference = Float.infinity
        for lag in lags where lag > 0 {
            let perFrame = difference(lag) / Float(lag)
            if perFrame < bestDifference {
                bestDifference = perFrame
                best = lag
            }
        }
        return best
    }
}
