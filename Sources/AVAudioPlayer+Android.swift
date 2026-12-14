#if os(Android)
import JNI
import Synchronization

@MainActor
public protocol AVAudioPlayerDelegate: AnyObject {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool)
}

public final class AVAudioPlayer: JNIObject {
    public override static var className: String { "org.uikit.AVAudioPlayer" }

    private let weakDelegate = Mutex(WeakDelegate())

    public var delegate: AVAudioPlayerDelegate? {
        get { weakDelegate.withLock { $0.delegate } }
        set { weakDelegate.withLock { $0.delegate = newValue } }
    }

    private let volumeBits = Atomic<UInt32>(Float(1).bitPattern)

    public var volume: Float {
        get { Float(bitPattern: volumeBits.load(ordering: .relaxed)) }
        set {
            volumeBits.store(newValue.bitPattern, ordering: .relaxed)
            try? call("setVolume", arguments: [Double(newValue)])
        }
    }

    public convenience init(contentsOf url: URL) throws {
        try self.init(arguments: JavaSDLView(getSDLView()), url)
        try? call("setSwiftInstancePtr", arguments: [swiftInstancePtr])
    }

    public var deviceCurrentTime: Double {
        return (try? call("getDeviceCurrentTime")) ?? 0
    }

    @discardableResult
    public func prepareToPlay() -> Bool {
        return (try? call("prepareToPlay")) ?? false
    }

    @discardableResult
    public func play(atTime time: Double) -> Bool {
        try? call("playAtTime", arguments: [time])
        return true
    }

    deinit {
        try? call("cleanup")
    }
}

@_cdecl("Java_org_uikit_AVAudioPlayer_nativeOnCompletion")
public func nativeOnAudioPlayerCompletion(
    env: UnsafeMutablePointer<JNIEnv>,
    cls: JavaObject,
    swiftInstancePtr: JavaLong,
    success: JavaBoolean
) {
    guard let player = AVAudioPlayer.from(swiftInstancePtr: swiftInstancePtr) else { return }
    Task { @MainActor in player.delegate?.audioPlayerDidFinishPlaying(player, successfully: success != 0) }
}

private struct WeakDelegate: Sendable {
    // Only accessed under `AVAudioPlayer.weakDelegate`'s lock, like Apple's `@unchecked Sendable` AVAudioPlayer's.
    nonisolated(unsafe) weak var delegate: AVAudioPlayerDelegate?
}

extension AVAudioPlayer {
    static func from(swiftInstancePtr: JavaLong) -> AVAudioPlayer? {
        guard let reference = UnsafeRawPointer(bitPattern: Int(swiftInstancePtr)) else { return nil }
        return Unmanaged<AVAudioPlayer>.fromOpaque(reference).takeUnretainedValue()
    }
}
#endif
