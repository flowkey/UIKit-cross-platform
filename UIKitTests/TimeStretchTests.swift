import XCTest
@testable import UIKit

final class TimeStretchTests: XCTestCase {
    private let sampleRate = 44100
    /// The stretcher keeps up to two of the longest pitch periods of input until more arrives, 1/65 s each.
    private let bufferedInputSeconds = 2.0 / 65

    /// One second of a stereo sine wave.
    private func sine(frequency: Double) -> [Float] {
        (0 ..< sampleRate).flatMap { frame -> [Float] in
            let value = Float(sin(2 * Double.pi * frequency * Double(frame) / Double(sampleRate))) * 0.5
            return [value, value]
        }
    }

    private func stretch(_ samples: [Float], speed: Double) throws -> [Float] {
        var timeStretch = try XCTUnwrap(TimeStretch(channelCount: 2, sampleRate: sampleRate))
        timeStretch.speed = speed

        // The samples go in chunks, as decoded audio arrives.
        var output: [Float] = []
        for start in stride(from: 0, to: samples.count, by: 2048) {
            let chunk = samples[start ..< min(start + 2048, samples.count)]
            output += chunk.withUnsafeBufferPointer { timeStretch.process($0) }
        }

        return output
    }

    /// The frequency of the left channel's middle half, from its upward zero crossings.
    private func frequency(of samples: [Float]) -> Double {
        let left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        let middle = left[left.count / 4 ..< left.count * 3 / 4]

        let neighbors = zip(middle, middle.dropFirst())
        let crossingCount = neighbors.filter { $0 < 0 && $1 >= 0 }.count
        let middleSeconds = Double(middle.count) / Double(sampleRate)
        return Double(crossingCount) / middleSeconds
    }

    func testSpeedOnePassesAudioThrough() throws {
        let input = sine(frequency: 440)
        XCTAssertEqual(try stretch(input, speed: 1), input)
    }

    func testHalfSpeedDoublesTheDurationAndKeepsThePitch() throws {
        let output = try stretch(sine(frequency: 440), speed: 0.5)
        let seconds = Double(output.count / 2) / Double(sampleRate)

        XCTAssertEqual(seconds, (1 - bufferedInputSeconds / 2) / 0.5, accuracy: bufferedInputSeconds)
        XCTAssertEqual(frequency(of: output), 440, accuracy: 5)
    }

    func testFasterSpeedShortensTheDurationAndKeepsThePitch() throws {
        let output = try stretch(sine(frequency: 440), speed: 1.5)
        let seconds = Double(output.count / 2) / Double(sampleRate)

        XCTAssertEqual(seconds, (1 - bufferedInputSeconds / 2) / 1.5, accuracy: bufferedInputSeconds)
        XCTAssertEqual(frequency(of: output), 440, accuracy: 5)
    }

    func testFormatsWithoutAPitchPeriodAreRejected() {
        XCTAssertNil(TimeStretch(channelCount: 0, sampleRate: sampleRate))
        XCTAssertNil(TimeStretch(channelCount: 2, sampleRate: 0))
        XCTAssertNil(TimeStretch(channelCount: 2, sampleRate: 399))
    }

    func testDegenerateSpeedsFinishWithoutTrapping() throws {
        let input = Array(sine(frequency: 440).prefix(sampleRate / 10))
        for speed in [0, .nan] {
            XCTAssertFalse(try stretch(input, speed: speed).isEmpty, "speed \(speed)")
        }

        XCTAssertTrue(try stretch(input, speed: .infinity).isEmpty)
    }
}
