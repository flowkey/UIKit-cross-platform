@_spi(UITest) import UIKit
import Dispatch
#if os(Android)
import Android
#else
import Darwin.C
#endif

public struct XCUIApplication: Sendable {
    public init() {}
    public var buttons: XCUIElementQuery { XCUIElementQuery(isInNavigationBar: false) }
    public var otherElements: XCUIElementQuery { XCUIElementQuery(isInNavigationBar: false) }
    public var navigationBars: XCUIElementQuery { XCUIElementQuery(isInNavigationBar: true) }
}

/// Matches by identifier or label on any view type, except that a navigation bar's has to be inside a `UINavigationBar`.
public struct XCUIElementQuery: Sendable {
    let isInNavigationBar: Bool

    public subscript(_ identifier: String) -> XCUIElement {
        XCUIElement(identifier: identifier, isInNavigationBar: isInNavigationBar)
    }
}

public struct XCUIElement: Sendable {
    let identifier: String
    let isInNavigationBar: Bool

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

    /// `velocity` is in scale factor per second, as in XCUITest.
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
        guard
            let window = UIApplication.shared?.keyWindow,
            let container = isInNavigationBar ? window.firstVisibleDescendant(where: { $0 is UINavigationBar }) : window
        else { return nil }
        return container.firstVisibleDescendant { $0.accessibilityIdentifier == identifier || $0.accessibilityLabel == identifier }
            ?? container.firstVisibleDescendant { ($0 as? UILabel)?.text == identifier }
    }

    @MainActor fileprivate func windowFrame() -> CGRect? {
        resolvedView().map { $0.convert($0.bounds, to: nil) }
    }
}

public struct XCUICoordinate: Sendable {
    let element: XCUIElement
    let normalizedOffset: CGVector

    @MainActor private func windowPoint() -> CGPoint? {
        element.windowFrame().map {
            CGPoint(x: $0.minX + $0.width * normalizedOffset.dx, y: $0.minY + $0.height * normalizedOffset.dy)
        }
    }

    public func press(forDuration duration: Double, thenDragTo otherCoordinate: XCUICoordinate) {
        drag(to: otherCoordinate, holdingFor: duration)
    }

    fileprivate func drag(to otherCoordinate: XCUICoordinate, holdingFor duration: Double = 0, stepCount: Int = 30) {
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
/// XCUITest's API is synchronous, so a blocking hop is the only way onto the main actor.
func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}

private func sleep(seconds: Double) {
    usleep(UInt32(seconds * 1_000_000))
}

private let clockStart = ContinuousClock.now

private var secondsSinceClockStart: Double {
    let elapsed = clockStart.duration(to: .now).components
    return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
}

/// One path per finger, all of the same length.
private func touch(along fingerPaths: [[CGPoint]], holdingFor holdDuration: Double = 0) {
    let fingers = onMain { SyntheticFingers(startingAt: fingerPaths.map { $0[0] }) }
    sleep(seconds: holdDuration)
    for step in 1..<fingerPaths[0].count {
        sleep(seconds: frameDuration)
        onMain { fingers.send(.moved, at: fingerPaths.map { $0[step] }) }
    }
    onMain { fingers.send(.ended, at: fingerPaths.map { $0.last! }) }
    waitForAnimationsToFinish()
}

@MainActor
private final class SyntheticFingers {
    private let event: UIEvent
    private let touches: [UITouch]

    init(startingAt points: [CGPoint]) {
        touches = points.enumerated().map { index, point in
            UITouch(touchId: syntheticTouchId - index, at: point, timestamp: secondsSinceClockStart)
        }
        event = UIEvent(touch: touches[0])
        UIApplication.shared?.sendEvent(event)
        for (touch, point) in zip(touches, points).dropFirst() {
            event.allTouches?.insert(touch)
            send(touch, .began, at: point)
        }
    }

    func send(_ phase: UITouchPhase, at points: [CGPoint]) {
        for (touch, point) in zip(touches, points) { send(touch, phase, at: point) }
    }

    private func send(_ touch: UITouch, _ phase: UITouchPhase, at point: CGPoint) {
        event.changedTouch = touch
        touch.updateAbsoluteLocation(point)
        touch.timestamp = secondsSinceClockStart
        touch.phase = phase
        UIApplication.shared?.sendEvent(event)
    }
}

/// The macOS mouse moves any active touch with id 0 (UIApplication+handleSDLEvents.swift), even on hover.
private let syntheticTouchId = -1

/// `hitTest` skips views that are animating, and XCUITest waits for animations before and after each action too.
private func waitForAnimationsToFinish() {
    let timeout = 10.0
    if !wait(timeout: timeout, until: { onMain { !UIView.animationsAreRunning } }) {
        XCTFail("Animations were still running after \(timeout) s")
    }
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
private extension UIView {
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
