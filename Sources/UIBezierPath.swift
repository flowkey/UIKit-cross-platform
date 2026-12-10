//
//  UIBezierPath.swift
//  UIKit
//
//  Copyright © flowkey. All rights reserved.
//

/// A minimal cross-platform `UIBezierPath`: the shape constructors, arcs drawn as chords, `append(_:)` and
/// `reversing()`, plus straight-line building with `move(to:)` / `addLine(to:)` / `close()`. Other curves and drawing
/// (`stroke`/`fill`, which need a graphics context) are iOS-only, so those uses stay behind `#if os(iOS)`.
public class UIBezierPath {
    private var roundedRects: [CGPath.RoundedRect] = []
    private var subpaths: [CGPath.Subpath] = []

    /// How far an arc's chords stray from its circle at most, in points. At 3x that is a third of a pixel.
    static let arcTolerance: CGFloat = 0.1
    /// Circles with a radius under 20,000 points need fewer.
    static let maximumArcChordCount = 1000

    public var cgPath: CGPath {
        roundedRects.isEmpty ? CGPath(subpaths: subpaths) : CGPath(roundedRects: roundedRects)
    }

    public init() {}

    public init(rect: CGRect) {
        roundedRects = [CGPath.RoundedRect(rect: rect, cornerRadius: 0)]
    }

    public init(roundedRect rect: CGRect, cornerRadius: CGFloat) {
        roundedRects = [CGPath.RoundedRect(rect: rect, cornerRadius: cornerRadius)]
    }

    public init(ovalIn rect: CGRect) {
        // Our renderer draws rounded rectangles: a max corner radius is an exact circle for a
        // square, and a stadium approximation for a non-square rect.
        roundedRects = [CGPath.RoundedRect(rect: rect, cornerRadius: min(rect.width, rect.height) / 2)]
    }

    public func append(_ path: UIBezierPath) {
        roundedRects += path.roundedRects
        subpaths += path.subpaths
    }

    public func reversing() -> UIBezierPath {
        let reversed = UIBezierPath()
        reversed.roundedRects = roundedRects.map {
            CGPath.RoundedRect(rect: $0.rect, cornerRadius: $0.cornerRadius, isReversed: !$0.isReversed)
        }
        reversed.subpaths = subpaths.map { CGPath.Subpath(points: $0.points.reversed(), isClosed: $0.isClosed) }
        return reversed
    }

    /// Clockwise runs through increasing angles, which turn clockwise on screen because y points down.
    public init(arcCenter center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        guard radius.isFinite, startAngle.isFinite, endAngle.isFinite else {
            return
        }

        let fullTurn = 2 * CGFloat.pi
        var sweep = endAngle - startAngle
        if clockwise, sweep < 0 {
            sweep = sweep.truncatingRemainder(dividingBy: fullTurn) + fullTurn
        }

        if !clockwise, sweep > 0 {
            sweep = sweep.truncatingRemainder(dividingBy: fullTurn) - fullTurn
        }

        sweep = min(max(sweep, -fullTurn), fullTurn)

        let chordCount = Self.chordCount(sweep: sweep, radius: radius)
        let points = (0 ... chordCount).map { index in
            let angle = startAngle + sweep * CGFloat(index) / CGFloat(chordCount)
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }

        subpaths = [CGPath.Subpath(points: points)]
    }

    static func chordCount(sweep: CGFloat, radius: CGFloat) -> Int {
        // A chord over an arc of length c strays at most c² / (8 · radius) from the circle.
        let chordLength = (8 * radius * arcTolerance).squareRoot()
        let chordCount = Int(clamping: (abs(sweep) * radius / chordLength).rounded(.up))
        return min(max(chordCount, 1), maximumArcChordCount)
    }

    public func move(to point: CGPoint) {
        subpaths.append(CGPath.Subpath(points: [point]))
    }

    public func addLine(to point: CGPoint) {
        guard !subpaths.isEmpty else { return move(to: point) }
        subpaths[subpaths.count - 1].points.append(point)
    }

    public func close() {
        guard !subpaths.isEmpty else { return }
        subpaths[subpaths.count - 1].isClosed = true
    }
}
