//
//  CGPath.swift
//  UIKit
//
//  Created by Geordie Jay on 30.05.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

/// A minimal cross-platform stand-in for CoreGraphics' `CGPath`. The SDL renderer draws rounded
/// rectangles and straight lines, so a path is either a bounding rectangle plus a corner radius
/// (the rect / rounded-rect / oval shapes `UIBezierPath` produces) or straight-line subpaths built
/// with `move(to:)` / `addLine(to:)`. Curves are not modelled.
///
/// A rounded rectangle can have one hole: a second rounded rectangle inside it, in the opposite direction, as the
/// non-zero winding rule fills it. Only a layer's shadow draws the hole. Other combinations of rounded rectangles fill
/// the outermost one, or their bounding box when none contains the rest.
public struct CGPath {
    public let boundingBox: CGRect
    public let cornerRadius: CGFloat
    /// No subpaths and no rectangles. A rectangle of zero size is not empty.
    public let isEmpty: Bool
    internal let hole: RoundedRect?
    internal let subpaths: [Subpath]

    struct Subpath {
        var points: [CGPoint]
        var isClosed = false
    }

    struct RoundedRect: Equatable {
        var rect: CGRect
        var cornerRadius: CGFloat
        var isReversed = false
    }

    init(boundingBox: CGRect, cornerRadius: CGFloat) {
        self.boundingBox = boundingBox
        self.cornerRadius = cornerRadius
        self.isEmpty = false
        self.hole = nil
        self.subpaths = []
    }

    init(roundedRects: [RoundedRect]) {
        let boundingBox = roundedRects.dropFirst().reduce(roundedRects[0].rect) { $0.union($1.rect) }
        let outer = roundedRects.first { $0.rect == boundingBox } ?? roundedRects[0]
        self.boundingBox = boundingBox
        self.cornerRadius = outer.cornerRadius
        self.isEmpty = false
        self.hole = roundedRects.count == 2 && outer.rect == boundingBox
            ? roundedRects.first { $0.isReversed != outer.isReversed && !$0.rect.isEmpty }
            : nil
        self.subpaths = []
    }

    init(subpaths: [Subpath]) {
        self.boundingBox = CGRect(boundingPoints: subpaths.lazy.flatMap(\.points))
        self.cornerRadius = 0
        self.isEmpty = subpaths.isEmpty
        self.hole = nil
        self.subpaths = subpaths
    }

    public init(rect: CGRect, transform: CGAffineTransform?) {
        self.init(boundingBox: rect, cornerRadius: 0)
    }
}
