#if os(Android)
import Synchronization

/// An observation made by `observe(_:changeHandler:)`.
///
/// It ends with `invalidate()` or when it is released, on any thread. Its work for ending runs once.
public final class NSKeyValueObservation: Sendable {
    private let onInvalidate: Mutex<(@Sendable () -> Void)?>

    init(onInvalidate: @escaping @Sendable () -> Void) {
        self.onInvalidate = Mutex(onInvalidate)
    }

    var isValid: Bool { onInvalidate.withLock { $0 != nil } }

    public func invalidate() {
        let onInvalidate = onInvalidate.withLock { $0.take() }
        onInvalidate?()
    }

    deinit { invalidate() }
}

public struct NSKeyValueObservedChange<Value> {}
#endif
