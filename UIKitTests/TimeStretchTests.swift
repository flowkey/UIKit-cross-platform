import XCTest
@testable import UIKit

final class TimeStretchTests: XCTestCase {
    private let sampleRate = 44100

    /// One second of a stereo sine wave.
    private func sine(frequency: Double) -> [Float] {
        (0 ..< sampleRate).flatMap { frame -> [Float] in
            let value = Float(sin(2 * Double.pi * frequency * Double(frame) / Double(sampleRate))) * 0.5
            return [value, value]
        }
    }

    private func stretch(_ samples: [Float], speed: Double) -> [Float] {
        var stretch = TimeStretch(channelCount: 2, sampleRate: sampleRate)
        stretch.speed = speed
        var output: [Float] = []
        // In chunks, as decoded audio arrives.
        for start in stride(from: 0, to: samples.count, by: 2048) {
            output += samples[start ..< min(start + 2048, samples.count)].withUnsafeBufferPointer { stretch.process($0) }
        }
        return output
    }

    /// The frequency of the left channel's middle half, from its upward zero crossings.
    private func frequency(of samples: [Float]) -> Double {
        let left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        let middle = left[left.count / 4 ..< left.count * 3 / 4]
        let crossings = zip(middle, middle.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(crossings) / (Double(middle.count) / Double(sampleRate))
    }

    func testSpeedOnePassesAudioThrough() {
        let input = sine(frequency: 440)
        XCTAssertEqual(stretch(input, speed: 1), input)
    }

    /// The stretcher keeps up to two of the longest pitch periods (1/65 s each) of input until more arrives.
    private let bufferedInputSeconds = 2.0 / 65

    func testHalfSpeedDoublesTheDurationAndKeepsThePitch() {
        let output = stretch(sine(frequency: 440), speed: 0.5)
        let seconds = Double(output.count / 2) / Double(sampleRate)
        XCTAssertEqual(seconds, (1 - bufferedInputSeconds / 2) / 0.5, accuracy: bufferedInputSeconds)
        XCTAssertEqual(frequency(of: output), 440, accuracy: 5)
    }

    func testFasterSpeedShortensTheDurationAndKeepsThePitch() {
        let output = stretch(sine(frequency: 440), speed: 1.5)
        let seconds = Double(output.count / 2) / Double(sampleRate)
        XCTAssertEqual(seconds, (1 - bufferedInputSeconds / 2) / 1.5, accuracy: bufferedInputSeconds)
        XCTAssertEqual(frequency(of: output), 440, accuracy: 5)
    }
}
