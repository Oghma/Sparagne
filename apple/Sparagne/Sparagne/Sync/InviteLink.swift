import Foundation

/// An invite as it travels: `https://server/invite#token`, the server's
/// address and the token in one thing to paste.
///
/// The token is in the fragment, which a browser never sends: the link opened
/// by mistake, or by a chat's preview of it, leaves the token in no log and
/// the invite unspent.
nonisolated struct InviteLink: Equatable, Sendable {
    /// What `AccountStore.serverURLText` would hold.
    let server: String
    let token: String

    private static let marker = "/invite#"

    init(server: URL, token: String) {
        self.server = Self.withoutTrailingSlashes(server.absoluteString)
        self.token = token
    }

    /// Finds the link in what was pasted, which may be the whole message it
    /// came in. `nil` when there is none.
    init?(pasted text: String) {
        guard let marker = text.range(of: Self.marker) else { return nil }
        let before = text[..<marker.lowerBound]
        let schemes = ["https://", "http://"].compactMap {
            before.range(of: $0, options: [.backwards, .caseInsensitive])?.lowerBound
        }
        guard let start = schemes.max() else { return nil }
        let address = String(before[start...])
        // The punctuation of a sentence around the link is not base64url.
        let token = text[marker.upperBound...].prefix {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
        guard !token.isEmpty, !address.contains(where: \.isWhitespace),
              let url = URL(string: address), let host = url.host(), !host.isEmpty,
              url.user() == nil
        else { return nil }
        self.init(server: url, token: String(token))
    }

    var text: String { server + Self.marker + token }

    var url: URL? { URL(string: server) }

    /// Whose server it is, for somebody about to type a password into it.
    var host: String { Self.host(of: url) }

    /// The host, with the port when it is not the scheme's own.
    static func host(of url: URL?) -> String {
        guard let url, let host = url.host() else { return "" }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// Whether `other` is the server of this invite, however its address is
    /// spelled. A session's token goes nowhere else.
    func isOn(_ other: URL) -> Bool {
        guard let url else { return false }
        return Self.origin(of: url) == Self.origin(of: other)
    }

    private static func origin(of url: URL) -> [String] {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "http" ? 80 : 443)
        return [scheme, url.host()?.lowercased() ?? "", "\(port)", withoutTrailingSlashes(url.path())]
    }

    private static func withoutTrailingSlashes(_ text: String) -> String {
        var text = text
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
