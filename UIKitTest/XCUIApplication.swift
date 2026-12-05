@_spi(UITest) import UIKit
import Dispatch
#if os(Android)
import Android
#else
import Darwin.C
#endif

public struct XCUIApplication {
    public init() {}
    public var buttons: XCUIElementQuery { XCUIElementQuery() }
    public var otherElements: XCUIElementQuery { XCUIElementQuery() }
    public var navigationBars: XCUIElementQuery { XCUIElementQuery() }
}

/// Matches by identifier or label only, the element type of the query is ignored.
public struct XCUIElementQuery {
    public subscript(_ identifier: String) -> XCUIElement { XCUIElement(identifier: identifier) }
}

public struct XCUIElement {
    let identifier: String

    public var exists: Bool { onMain { resolvedView() != nil } }

    public var frame: CGRect {
        guard let frame = onMain({ windowFrame() }) else {
            XCTFail("No matches found for \"\(identifier)\"")
            return .zero
        }
        return frame
    }

    @discardableResult
    public func waitForExistence(timeout: Double) -> Bool {
        wait(timeout: timeout) { exists }
    }

    public func tap() {
        waitForAnimationsToFinish()
        let point = onMain { () -> CGPoint? in
            guard let view = resolvedView(), let window = view.window else { return nil }
            return window.hittablePoint(for: view)
        }
        guard let point else {
            XCTFail("Failed to tap \"\(identifier)\": no hittable match found")
            return
        }
        touch(along: [[point]])
    }

    public func swipeLeft() {
        let start = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.drag(to: coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)), stepCount: 6)
    }

    /// Two fingers on either side of the centre, `velocity` in scale factor per second as in XCUITest.
    public func pinch(withScale scale: CGFloat, velocity: CGFloat) {
        waitForAnimationsToFinish()
        let frame = self.frame
        let duration = Double(abs(scale - 1) / abs(velocity))
        let stepCount = max(Int(duration / frameDuration), 2)
        let startOffset = min(frame.width, frame.height) / 4
        let fingerPaths = [-1.0, 1.0].map { direction in
            linePath(
                from: CGPoint(x: frame.midX + direction * startOffset, y: frame.midY),
                to: CGPoint(x: frame.midX + direction * startOffset * scale, y: frame.midY),
                stepCount: stepCount
            )
        }
        touch(along: fingerPaths)
    }

    public func coordinate(withNormalizedOffset normalizedOffset: CGVector) -> XCUICoordinate {
        XCUICoordinate(element: self, normalizedOffset: normalizedOffset)
    }

    @MainActor private func resolvedView() -> UIView? {
        guard let window = UIApplication.shared?.keyWindow else { return nil }
        return window.firstVisibleDescendant { $0.accessibilityIdentifier == identifier || $0.accessibilityLabel == identifier }
            ?? window.firstVisibleDescendant { ($0 as? UILabel)?.text == identifier }
    }

    @MainActor fileprivate func windowFrame() -> CGRect? {
        resolvedView().map { $0.convert($0.bounds, to: nil) }
    }
}

public struct XCUICoordinate {
    let element: XCUIElement
    let normalizedOffset: CGVector

    @MainActor private func windowPoint() -> CGPoint? {
        element.windowFrame().map {
            CGPoint(x: $0.minX + $0.width * normalizedOffset.dx, y: $0.minY + $0.height * normalizedOffset.dy)
        }
    }

    public func press(forDuration duration: Double, thenDragTo otherCoordinate: XCUICoordinate) {
        drag(to: otherCoordinate, holdingFor: duration, stepCount: 30)
    }

    fileprivate func drag(to otherCoordinate: XCUICoordinate, holdingFor duration: Double = 0, stepCount: Int) {
        waitForAnimationsToFinish()
        let (start, end) = onMain { (windowPoint(), otherCoordinate.windowPoint()) }
        guard let start, let end else {
            XCTFail("Failed to drag from \"\(element.identifier)\" to \"\(otherCoordinate.element.identifier)\": no match found")
            return
        }
        touch(along: [linePath(from: start, to: end, stepCount: stepCount)], holdingFor: duration)
    }
}

private func linePath(from start: CGPoint, to end: CGPoint, stepCount: Int) -> [CGPoint] {
    (0...stepCount).map { step in
        let progress = CGFloat(step) / CGFloat(stepCount)
        return CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
    }
}

private let frameDuration = 1.0 / 60

/// UIKit runs on the main thread, the tests on their own one, so the app keeps drawing while a test waits.
private func onMain<T>(_ body: @MainActor () -> T) -> T {
    DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}

private func sleep(seconds: Double) {
    usleep(UInt32(seconds * 1_000_000))
}

private let clockStart = ContinuousClock.now

private var secondsSinceClockStart: Double {
    let elapsed = clockStart.duration(to: .now).components
    return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
}

/// One path per finger, all of the same length. Fingers join and move like SDL's finger events do.
private func touch(along fingerPaths: [[CGPoint]], holdingFor holdDuration: Double = 0) {
    let (event, touches) = onMain {
        let touches = fingerPaths.enumerated().map { index, path in
            UITouch(touchId: syntheticTouchId - index, at: path[0], timestamp: secondsSinceClockStart)
        }
        let event = UIEvent(touch: touches[0])
        for (touch, path) in zip(touches, fingerPaths) {
            event.allTouches?.insert(touch)
            event.send(touch, .began, at: path[0])
        }
        return (event, touches)
    }
    sleep(seconds: holdDuration)
    for step in 1..<fingerPaths[0].count {
        sleep(seconds: frameDuration)
        onMain {
            for (touch, path) in zip(touches, fingerPaths) { event.send(touch, .moved, at: path[step]) }
        }
    }
    onMain {
        for (touch, path) in zip(touches, fingerPaths) { event.send(touch, .ended, at: path.last!) }
    }
    waitForAnimationsToFinish()
}

/// The macOS mouse moves any active touch with id 0 (UIApplication+handleSDLEvents.swift), even on hover.
private let syntheticTouchId = -1

/// `hitTest` skips views that are animating, and XCUITest waits for animations before and after each action too.
private func waitForAnimationsToFinish() {
    wait(timeout: 10) { onMain { !UIView.animationsAreRunning } }
}

@discardableResult
private func wait(timeout: Double, until condition: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        sleep(seconds: frameDuration)
    }
    return true
}

@MainActor
private extension UIEvent {
    func send(_ touch: UITouch, _ phase: UITouchPhase, at point: CGPoint) {
        changedTouch = touch
        touch.updateAbsoluteLocation(point)
        touch.timestamp = secondsSinceClockStart
        touch.phase = phase
        UIApplication.shared?.sendEvent(self)
    }
}

@MainActor
private extension UIView {
    /// Skips hidden and transparent views and their subviews, as `hitTest` does, front to back.
    func firstVisibleDescendant(where predicate: (UIView) -> Bool) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if predicate(self) { return self }
        for subview in subviews.reversed() {
            if let match = subview.firstVisibleDescendant(where: predicate) { return match }
        }
        return nil
    }

    /// The centre of `target` in `self`, unless something covers it. A label matched by its text counts as hit
    /// when its button is.
    func hittablePoint(for target: UIView) -> CGPoint? {
        let point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: self)
        guard let hitView = hitTest(point, with: nil),
              hitView.isDescendant(of: target) || target.isDescendant(of: hitView)
        else { return nil }
        return point
    }
}
