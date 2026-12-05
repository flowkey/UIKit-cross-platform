#if os(Android)
/// Plays an `AVPlayerItem`'s video and audio, shown by an `AVPlayerLayer`.
@MainActor
public final class AVPlayer {
    public enum Status: Sendable {
        case unknown, readyToPlay, failed
    }

    public enum TimeControlStatus: Sendable {
        case paused, waitingToPlayAtSpecifiedRate, playing
    }

    public enum ActionAtItemEnd: Sendable {
        case advance, pause, none
    }

    public private(set) var currentItem: AVPlayerItem?
    public var actionAtItemEnd: ActionAtItemEnd = .advance

    public private(set) var status: Status = .unknown {
        didSet {
            if status != oldValue {
                notifyObservers(of: \AVPlayer.status)
            }
        }
    }

    public private(set) var timeControlStatus: TimeControlStatus = .paused {
        didSet {
            if timeControlStatus != oldValue {
                notifyObservers(of: \AVPlayer.timeControlStatus)
            }
        }
    }

    let playback: MediaPlayback?
    private var isWaitingForData = false

    private var observers: [Int: (keyPath: AnyKeyPath, notify: (AVPlayer) -> Void)] = [:]
    private var lastObserverIdentifier = 0

    public convenience init(playerItem: AVPlayerItem?) {
        let asset = playerItem?.asset as? AVURLAsset
        self.init(playerItem: playerItem, playback: asset?.makeReader().map { MediaPlayback(source: $0.source) })
    }

    /// Plays `playback`, which tests make from a local file.
    init(playerItem: AVPlayerItem?, playback: MediaPlayback?) {
        currentItem = playerItem
        self.playback = playback
        guard let playback else {
            status = .failed
            return
        }

        playback.onWaitingChange = { [weak self] isWaiting in
            self?.isWaitingForData = isWaiting
            self?.updateTimeControlStatus()
        }

        playback.onEnd = { [weak self] in
            guard let self, actionAtItemEnd == .pause else {
                return
            }

            pause()
        }

        playback.onFailure = { [weak self] in self?.status = .failed }
        playback.onVideoSize = { [weak self] in self?.currentItem?.presentationSize = $0 }

        playback.onReady = { [weak self] in
            guard let self, status == .unknown else {
                return
            }

            status = .readyToPlay
        }

        playback.onFrame = { [weak self] in self?.frameObserver?() }
    }

    deinit {
        playback?.stop()
    }

    /// Set by the `AVPlayerLayer` showing this player's video.
    var frameObserver: (() -> Void)?

    /// The speed the player plays at, or 0 when it is paused.
    public var rate: Float = 0 {
        didSet {
            if rate == oldValue {
                return
            }

            if rate > 0 {
                playback?.speed = Double(rate)
                playback?.play()
            } else {
                playback?.pause()
            }

            notifyObservers(of: \AVPlayer.rate)
            updateTimeControlStatus()
        }
    }

    public func play() { rate = 1 }
    public func pause() { rate = 0 }

    public var volume: Float = 1 {
        didSet { updateVolume() }
    }

    public var isMuted = false {
        didSet { updateVolume() }
    }

    private func updateVolume() {
        playback?.volume = isMuted ? 0 : volume
    }

    public func currentTime() -> CMTime {
        CMTime(microseconds: playback?.currentMicroseconds() ?? 0)
    }

    /// Shows the frame at `time`, or one up to `toleranceBefore` before it.
    public func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
        playback?.seek(to: time.microseconds, tolerance: toleranceBefore.microseconds)
    }

    private func updateTimeControlStatus() {
        timeControlStatus = if rate == 0 {
            .paused
        } else if isWaitingForData {
            .waitingToPlayAtSpecifiedRate
        } else {
            .playing
        }
    }

    // MARK: Key-value observing

    /// Calls `changeHandler` whenever the property at `keyPath` changes.
    ///
    /// Only `status`, `timeControlStatus` and `rate` are observable.
    public func observe<Value>(
        _ keyPath: KeyPath<AVPlayer, Value>,
        changeHandler: @escaping (AVPlayer, NSKeyValueObservedChange<Value>) -> Void
    ) -> NSKeyValueObservation {
        lastObserverIdentifier &+= 1
        let identifier = lastObserverIdentifier

        // An observation may be released off the main thread, so its entry goes on the next main turn.
        let observation = NSKeyValueObservation(onInvalidate: { [weak self] in
            guard let self else {
                return
            }

            Task { @MainActor in _ = self.observers.removeValue(forKey: identifier) }
        })

        let notify: (AVPlayer) -> Void = { [weak observation] player in
            if observation?.isValid == true {
                changeHandler(player, NSKeyValueObservedChange())
            }
        }

        observers[identifier] = (keyPath, notify)
        return observation
    }

    private func notifyObservers(of keyPath: AnyKeyPath) {
        for observer in observers.values where observer.keyPath == keyPath {
            observer.notify(self)
        }
    }
}
#endif
