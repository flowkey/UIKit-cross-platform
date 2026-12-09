#if os(Android)
import Synchronization

/// An observation made by `observe(_:changeHandler:)`.
///
/// It ends with `invalidate()` or when it is released, on any thread. Its work for ending runs once.
public final class NSKeyValueObservation: Sendable {
    private let onInvalidate: Mutex<CallbackHolder?>

    init(onInvalidate: @escaping @Sendable () -> Void) {
        self.onInvalidate = Mutex(CallbackHolder(callback: onInvalidate))
    }

    var isValid: Bool { onInvalidate.withLock { $0 != nil } }

    public func invalidate() {
        onInvalidate.withLock { $0.take() }?.callback()
    }

    deinit { invalidate() }
}

/// A closure stored directly in the generic `Mutex` is re-wrapped in thunks on every `withLock`.
private struct CallbackHolder: Sendable {
    let callback: @Sendable () -> Void
}

public struct NSKeyValueObservedChange<Value> {}
#endif
