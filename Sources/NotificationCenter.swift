import Synchronization
#if os(Android)
import var JNI.isMainThread
#elseif canImport(Darwin)
import class Foundation.Thread
private var isMainThread: Bool {
    return Thread.isMainThread
}
#endif

public final class NotificationCenter: Sendable {
    public static let `default` = NotificationCenter()

    internal init() {}

    private let observers = Mutex<[Notification.Name: [NotificationCenterObserver]]>([:])

    public func addObserver(
        forName name: Notification.Name,
        object: AnyObject?,
        queue: OperationQueue?,
        using callback: @escaping (@Sendable (Notification) -> Void)
    ) -> NotificationCenterObserver {
        let observer = NotificationCenterObserver(object: object, queue: queue, callback: callback)
        observers.withLock { $0[name, default: []].append(observer) }
        return observer
    }

    public func removeObserver(
        _ observer: NotificationCenterObserver,
        name: Notification.Name? = nil,
        object anObject: AnyObject? = nil // unused
    ) {
        observers.withLock { observers in
            for notificationName in observers.keys {
                if let name = name, name != notificationName { continue }
                observers[notificationName]!.removeAll(where: { $0 === observer })
            }
        }
    }

    public func post(name: Notification.Name, object: AnyObject?) {
        // Apple's NotificationCenter hands the poster's object to the observer's queue too.
        nonisolated(unsafe) let notification = Notification(name: name, object: object)
        let observers = self.observers.withLock { $0[name] ?? [] }
        observers.forEach({ observer in
            if let object, let observedObject = observer.object, observedObject != ObjectIdentifier(object) { return }
            if observer.queue == .main && !isMainThread {
                Task { @MainActor in observer.callback(notification) }
            } else {
                observer.callback(notification)
            }
        })
    }
}

public final class NotificationCenterObserver: Sendable {
    let object: ObjectIdentifier?
    let callback: (@Sendable (Notification) -> Void)
    let queue: OperationQueue?

    fileprivate init(object: AnyObject?, queue: OperationQueue?, callback: @escaping (@Sendable (Notification) -> Void)) {
        self.callback = callback
        self.object = object.map(ObjectIdentifier.init)
        self.queue = queue
    }
}

public struct OperationQueue: Equatable, Sendable {
    private var id: String
    public static let main = OperationQueue(id: "main")
}
