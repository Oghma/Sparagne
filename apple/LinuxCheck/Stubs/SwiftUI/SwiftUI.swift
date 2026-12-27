@_exported import Foundation
@_exported import Observation

// What the app's code without views takes from SwiftUI: a color to compare and
// the keys. A file with a view in it does not compile on Linux.

public struct Color: Hashable, Sendable {
    public enum RGBColorSpace: Sendable { case sRGB }

    private let components: [Double]

    public init(_ colorSpace: RGBColorSpace, red: Double, green: Double, blue: Double, opacity: Double) {
        components = [red, green, blue, opacity]
    }
}

public enum KeyPress {
    public enum Result: Sendable { case handled, ignored }
}

public struct KeyEquivalent: ExpressibleByExtendedGraphemeClusterLiteral, Hashable, Sendable {
    public let character: Character

    public init(_ character: Character) { self.character = character }
    public init(extendedGraphemeClusterLiteral value: Character) { character = value }

    // The characters AppKit gives the arrows.
    public static let leftArrow = KeyEquivalent("\u{F702}")
    public static let rightArrow = KeyEquivalent("\u{F703}")
}

public struct EventModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = EventModifiers(rawValue: 1 << 1)
    public static let option = EventModifiers(rawValue: 1 << 3)
    public static let command = EventModifiers(rawValue: 1 << 4)
}
