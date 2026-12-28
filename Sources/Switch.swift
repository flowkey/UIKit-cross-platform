// Note: we deliberately don't wrap UISwitch.
// This allows us to have a somewhat custom API free of objc selectors etc.

open class Switch: UIControl {
    private let tapGestureRecognizer = UITapGestureRecognizer()
    private let thumb = UIView(frame: CGRect(origin: CGPoint(x: thumbInset, y: thumbInset), size: thumbSize))

    public var onTintColor: UIColor? = defaultOnTintColor {
        didSet { updateAppearance() }
    }

    public var thumbTintColor: UIColor? = .white {
        didSet { updateAppearance() }
    }

    public var onPress: ((Bool) -> Void)?

    public var isOn = false {
        didSet { updateAppearance() }
    }

    public init() {
        super.init(frame: CGRect(origin: .zero, size: trackSize))
        layer.cornerRadius = trackSize.height / 2
        thumb.layer.cornerRadius = thumbSize.height / 2
        addSubview(thumb)
        updateAppearance()

        tapGestureRecognizer.onAction = { [weak self] in
            guard let self else { return }
            self.setOn(!self.isOn, animated: true)
            self.onPress?(self.isOn)
        }
        addGestureRecognizer(tapGestureRecognizer)
    }

    public func setOn(_ isOn: Bool, animated: Bool) {
        if animated {
            UIView.animate(withDuration: animationTime) {
                self.isOn = isOn
            }
        } else {
            self.isOn = isOn
        }
    }

    private func updateAppearance() {
        thumb.frame.origin.x = isOn ? trackSize.width - thumbInset - thumbSize.width : thumbInset
        thumb.backgroundColor = thumbTintColor
        backgroundColor = isOn ? onTintColor : offTrackColor
    }
}

// The dimensions and colors of UISwitch on iOS 26.
@MainActor private let trackSize = CGSize(width: 63, height: 28)
@MainActor private let thumbSize = CGSize(width: 39, height: 24)
@MainActor private let thumbInset: CGFloat = 2
@MainActor private let animationTime = 0.25

@MainActor private let defaultOnTintColor = UIColor(red: 52 / 255, green: 199 / 255, blue: 89 / 255, alpha: 1)
@MainActor private let offTrackColor = UIColor(red: 120 / 255, green: 120 / 255, blue: 128 / 255, alpha: 0.2)
