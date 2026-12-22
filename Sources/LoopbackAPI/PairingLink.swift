import Foundation

/// What the QR code in the dashboard holds (Settings, Connect the iPhone
/// app): the server's address, the account, and a code that works once, for a
/// few minutes.
///
/// Read it with a scanner inside your app. The link itself opens Loopback's
/// own app: iOS gives a web link only to the app its domain vouches for.
public struct PairingLink: Equatable, Sendable {
    public let server: URL
    /// The account the code is said to be for. Show it, with the address,
    /// before connecting; signing in checks that the server agrees.
    public let username: String
    public let code: String

    /// Nil for anything that isn't such a link.
    public init?(_ text: String) {
        guard let link = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              link.scheme?.lowercased() == "https",
              link.host?.lowercased() == "loopback.ardenlab.dev",
              link.port == nil || link.port == 443,
              link.user == nil, link.password == nil,
              link.path == "/connect" || link.path == "/connect/",
              let fragment = link.percentEncodedFragment else { return nil }
        // The part after the # is written like a query.
        var values = URLComponents()
        values.percentEncodedQuery = fragment
        func value(_ name: String) -> String? {
            values.queryItems?.first { $0.name == name }?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let code = value("code"), (1...200).contains(code.count),
              let username = value("user"), (1...64).contains(username.count),
              let address = value("server"), let server = try? ServerAddress.parse(address, assumingHTTPS: false)
        else { return nil }
        self.server = server
        self.username = username
        self.code = code
    }
}

/// A server address as an athlete types it.
public enum ServerAddress {
    /// Trims, adds https when no scheme is given, and drops what a server
    /// address has no use for. Throws `LoopbackError.invalidAddress`.
    public static func parse(_ text: String) throws -> URL {
        try parse(text, assumingHTTPS: true)
    }

    static func parse(_ text: String, assumingHTTPS: Bool) throws -> URL {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if assumingHTTPS, !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { throw LoopbackError.invalidAddress }
        parts.scheme = scheme
        parts.query = nil
        parts.fragment = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw LoopbackError.invalidAddress }
        return url
    }
}
