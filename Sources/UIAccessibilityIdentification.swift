public protocol UIAccessibilityIdentification {
    @MainActor var accessibilityIdentifier: String? { get set }
}
