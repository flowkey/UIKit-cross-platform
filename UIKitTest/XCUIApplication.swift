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
        touch(along: [point])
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
        waitForAnimationsToFinish()
        let (start, end) = onMain { (windowPoint(), otherCoordinate.windowPoint()) }
        guard let start, let end else {
            XCTFail("Failed to drag from \"\(element.identifier)\" to \"\(otherCoordinate.element.identifier)\": no match found")
            return
        }
        let stepCount = 30
        let path = (0...stepCount).map { step in
            let progress = CGFloat(step) / CGFloat(stepCount)
            return CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
        }
        touch(along: path, holdingFor: duration)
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

private func touch(along path: [CGPoint], holdingFor holdDuration: Double = 0) {
    guard let start = path.first, let end = path.last else { return }
    let event = onMain {
        let event = UIEvent(touch: UITouch(touchId: syntheticTouchId, at: start, timestamp: secondsSinceClockStart))
        UIApplication.shared?.sendEvent(event)
        return event
    }
    sleep(seconds: holdDuration)
    for point in path.dropFirst() {
        sleep(seconds: frameDuration)
        onMain { event.send(.moved, at: point) }
    }
    onMain { event.send(.ended, at: end) }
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
    func send(_ phase: UITouchPhase, at point: CGPoint) {
        guard let touch = allTouches?.first else { return }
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
