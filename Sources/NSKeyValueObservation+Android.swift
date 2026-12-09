#if os(Android)
import Synchronization

/// An observation made by `observe(_:changeHandler:)`.
///
/// It ends with `invalidate()` or when it is released, on any thread. Its work for ending runs once.
public final class NSKeyValueObservation: Sendable {
    private let onInvalidate: Mutex<InvalidationHolder?>

    init(onInvalidate: @escaping @Sendable () -> Void) {
        self.onInvalidate = Mutex(InvalidationHolder(onInvalidate: onInvalidate))
    }

    var isValid: Bool { onInvalidate.withLock { $0 != nil } }

    public func invalidate() {
        let onInvalidate = onInvalidate.withLock { $0.take() }
        onInvalidate?.onInvalidate()
    }

    deinit { invalidate() }
}

/// A closure stored directly in the generic `Mutex` is re-wrapped in thunks on every `withLock`.
private struct InvalidationHolder: Sendable {
    let onInvalidate: @Sendable () -> Void
}

public struct NSKeyValueObservedChange<Value> {}
#endif
