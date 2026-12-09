//
//  UIBezierPath.swift
//  UIKit
//
//  Copyright © flowkey. All rights reserved.
//

/// A minimal cross-platform `UIBezierPath`: the shape constructors, `append(_:)` and `reversing()`, plus straight-line
/// building with `move(to:)` / `addLine(to:)` / `close()`. Curves and drawing (`stroke`/`fill`, which need a graphics
/// context) are iOS-only and intentionally not provided here, so those uses stay behind `#if os(iOS)`.
public class UIBezierPath {
    private var roundedRects: [CGPath.RoundedRect] = []
    private var subpaths: [CGPath.Subpath] = []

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
