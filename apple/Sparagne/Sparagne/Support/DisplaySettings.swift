import Observation
import SwiftUI
import Synchronization

/// How large the app writes its text, picked in Settings.
nonisolated enum TextSize: String, CaseIterable, Sendable {
    case small
    case standard
    case large
    case larger

    /// What every font size, and every length that has to hold a line of
    /// text (`Metrics.scaled`), is multiplied by. The largest stops where the
    /// statement import's sheet still fits a laptop's screen.
    var scale: CGFloat {
        switch self {
        case .small: 0.92
        case .standard: 1
        case .large: 1.12
        case .larger: 1.25
        }
    }

    var label: String {
        switch self {
        case .small: String(localized: "textSize.small", defaultValue: "Small")
        case .standard: String(localized: "textSize.standard", defaultValue: "Default")
        case .large: String(localized: "textSize.large", defaultValue: "Large")
        case .larger: String(localized: "textSize.larger", defaultValue: "Larger")
        }
    }
}

/// What `Face` and `Metrics` draw with: the text size.
///
/// Observable, so a view that asked `Face` for a font while drawing draws
/// again when the setting changes, with nothing to pass down. The registrar is
/// called by hand rather than through `@Observable` because the fonts and the
/// metrics are read off the main actor too, and the values need a lock there.
nonisolated final class DisplaySettings: Observable, Sendable {
    static let shared = DisplaySettings()
    static let textSizeKey = "textSize"

    private let registrar = ObservationRegistrar()
    private let currentTextSize: Mutex<TextSize>
    /// `UserDefaults` locks for itself.
    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.string(forKey: Self.textSizeKey).flatMap(TextSize.init(rawValue:))
        currentTextSize = Mutex(stored ?? .standard)
    }

    /// Kept for the next launch as soon as it is set.
    var textSize: TextSize {
        get {
            registrar.access(self, keyPath: \.textSize)
            return currentTextSize.withLock { $0 }
        }
        set {
            registrar.withMutation(of: self, keyPath: \.textSize) {
                currentTextSize.withLock { $0 = newValue }
            }
            defaults.set(newValue.rawValue, forKey: Self.textSizeKey)
        }
    }
}
