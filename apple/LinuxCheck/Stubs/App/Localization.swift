import Foundation

// Foundation on Linux has no `String(localized:)`. This one reads the app's
// own `Localizable.xcstrings` for the main bundle, in its source language
// (English), and the compiled tables of any other bundle.

nonisolated extension String {
    init(
        localized key: LocalizationValue, table: String? = nil, bundle: Bundle? = nil,
        locale: Locale = .current, comment: StaticString? = nil
    ) {
        self = StringTable.of(bundle).text(key.key, default: key.key, key.arguments, locale: locale)
    }

    init(
        localized key: StaticString, defaultValue: LocalizationValue, table: String? = nil,
        bundle: Bundle? = nil, locale: Locale = .current, comment: StaticString? = nil
    ) {
        self = StringTable.of(bundle).text(
            "\(key)", default: defaultValue.key, defaultValue.arguments, locale: locale)
    }

    /// The catalog key a literal becomes, each interpolation a placeholder
    /// by its type, with the values.
    struct LocalizationValue: ExpressibleByStringInterpolation, Sendable {
        enum Argument: Sendable {
            case text(String)
            case integer(Int64)
            case double(Double)
        }

        let key: String
        let arguments: [Argument]

        init(_ value: String) { self.init(stringLiteral: value) }

        init(stringLiteral value: String) {
            key = value
            arguments = []
        }

        init(stringInterpolation: StringInterpolation) {
            key = stringInterpolation.key
            arguments = stringInterpolation.arguments
        }

        struct StringInterpolation: StringInterpolationProtocol {
            var key = ""
            var arguments: [Argument] = []

            init(literalCapacity: Int, interpolationCount: Int) {}

            mutating func appendLiteral(_ literal: String) {
                key += literal.replacing("%", with: "%%")
            }

            private mutating func append(_ placeholder: String, _ argument: Argument) {
                key += placeholder
                arguments.append(argument)
            }

            // The types Foundation takes, each with its own placeholder: a
            // type missing here is one the app cannot interpolate either.
            mutating func appendInterpolation(_ value: String) { append("%@", .text(value)) }
            mutating func appendInterpolation(_ value: Substring) { append("%@", .text(String(value))) }
            mutating func appendInterpolation(_ value: Int) { append("%lld", .integer(Int64(value))) }
            mutating func appendInterpolation(_ value: Int64) { append("%lld", .integer(value)) }
            mutating func appendInterpolation(_ value: Int32) { append("%d", .integer(Int64(value))) }
            mutating func appendInterpolation(_ value: UInt) { append("%llu", .integer(Int64(value))) }
            mutating func appendInterpolation(_ value: UInt32) { append("%u", .integer(Int64(value))) }
            mutating func appendInterpolation(_ value: UInt64) { append("%llu", .integer(Int64(value))) }
            mutating func appendInterpolation(_ value: Double) { append("%lf", .double(value)) }

            mutating func appendInterpolation<F: FormatStyle>(_ value: F.FormatInput, format: F)
            where F.FormatOutput == String {
                append("%@", .text(format.format(value)))
            }
        }
    }
}

/// The strings of one bundle, in one language.
private nonisolated struct StringTable: Sendable {
    enum Entry: Sendable {
        case plain(String)
        case plural(one: String, other: String)
    }

    var entries: [String: Entry] = [:]

    static let app = StringTable(
        catalog: URL(filePath: #filePath).appending(path: "../../../../../Sparagne/Sparagne/Resources/Localizable.xcstrings")
            .standardizedFileURL)

    static func of(_ bundle: Bundle?) -> StringTable {
        guard let bundle, bundle.bundlePath != Bundle.main.bundlePath else { return app }
        return StringTable(compiled: bundle.bundleURL)
    }

    private struct Catalog: Decodable {
        struct Unit: Decodable { let value: String }
        struct Variation: Decodable { let stringUnit: Unit }
        struct Variations: Decodable { let plural: [String: Variation] }
        struct Localization: Decodable {
            let stringUnit: Unit?
            let variations: Variations?
        }
        struct Entry: Decodable { let localizations: [String: Localization]? }

        let sourceLanguage: String
        let strings: [String: Entry]
    }

    init(catalog url: URL) {
        do {
            let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
            entries = catalog.strings.compactMapValues { entry in
                let text = entry.localizations?[catalog.sourceLanguage]
                if let plural = text?.variations?.plural, let other = plural["other"]?.stringUnit.value {
                    return .plural(one: plural["one"]?.stringUnit.value ?? other, other: other)
                }
                return text?.stringUnit.map { .plain($0.value) }
            }
        } catch {
            fatalError("cannot read \(url.path): \(error)")
        }
    }

    /// The one language folder of a macOS bundle, found by hand: Foundation on
    /// Linux does not look for it there.
    init(compiled bundle: URL) {
        let resources = bundle.appending(path: "Contents/Resources")
        let folders = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? []
        guard let language = folders.first(where: { $0.pathExtension == "lproj" }) else { return }
        func plist(_ name: String) -> [String: Any] {
            guard let data = try? Data(contentsOf: language.appending(path: name)) else { return [:] }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
        }
        for (key, value) in plist("Localizable.strings") {
            if let value = value as? String { entries[key] = .plain(value) }
        }
        for (key, value) in plist("Localizable.stringsdict") {
            guard let count = (value as? [String: Any])?["count"] as? [String: Any],
                let other = count["other"] as? String
            else { continue }
            entries[key] = .plural(one: count["one"] as? String ?? other, other: other)
        }
    }

    func text(
        _ key: String, default fallback: String, _ arguments: [String.LocalizationValue.Argument], locale: Locale
    ) -> String {
        let format =
            switch entries[key] {
            case .plain(let value): value
            // English and Italian alike: one for 1, other for the rest.
            case .plural(let one, let other): Self.isOne(arguments) ? one : other
            case nil: fallback
            }
        return arguments.isEmpty && !format.contains("%%") ? format : Self.fill(format, arguments, locale)
    }

    private static func isOne(_ arguments: [String.LocalizationValue.Argument]) -> Bool {
        for case .integer(let count) in arguments { return count == 1 }
        return false
    }

    /// `%@`, `%lld` and `%2$@` replaced by the values, numbers in `locale`.
    private static func fill(
        _ format: String, _ arguments: [String.LocalizationValue.Argument], _ locale: Locale
    ) -> String {
        var next = 0
        return format.replacing(/%(?:%|(?:(\d+)\$)?(?:@|lld|llu|lf|d|u))/) { match in
            if match.output.0 == "%%" { return "%" }
            let index: Int
            if let position = match.output.1.flatMap({ Int($0) }) {
                index = position - 1
            } else {
                index = next
                next += 1
            }
            guard arguments.indices.contains(index) else { return String(match.output.0) }
            return switch arguments[index] {
            case .text(let value): value
            case .integer(let value): value.formatted(.number.locale(locale))
            case .double(let value): value.formatted(.number.precision(.fractionLength(6)).locale(locale))
            }
        }
    }
}
