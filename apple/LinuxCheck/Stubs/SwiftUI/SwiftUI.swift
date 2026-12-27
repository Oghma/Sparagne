@_exported import Foundation
@_exported import Observation

// What the app's code without views takes from SwiftUI: a color to compare and
// a key's answer. A file with a view in it does not compile on Linux.

public struct Color: Equatable, Sendable {
    public enum RGBColorSpace: Sendable { case sRGB }

    private let components: [Double]

    public init(_ colorSpace: RGBColorSpace, red: Double, green: Double, blue: Double, opacity: Double) {
        components = [red, green, blue, opacity]
    }
}

public enum KeyPress {
    public enum Result: Sendable { case handled, ignored }
}
