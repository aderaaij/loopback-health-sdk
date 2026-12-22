import Foundation

/// A server's version, as in 0.1.54.
public struct ServerVersion: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Reads "0.1.54", also with a leading "v" or a suffix after "-" or "+".
    public init?(_ text: String) {
        var core = text.trimmingCharacters(in: .whitespaces)[...]
        if core.first == "v" || core.first == "V" { core = core.dropFirst() }
        core = core.prefix { $0 != "-" && $0 != "+" }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return nil }
        self.init(parts[0]!, parts.count > 1 ? parts[1]! : 0, parts.count > 2 ? parts[2]! : 0)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Whether a server and this version of the SDK fit together. Something to
/// tell the athlete about, never a reason to refuse to work.
public enum ServerCompatibility: Equatable, Sendable {
    case compatible
    /// Older than the SDK was made for: some requests may fail. Update the server.
    case serverOutdated(ServerVersion)
    /// A newer line than the SDK knows, which may have changed the API.
    /// Update the SDK in the app.
    case sdkOutdated(ServerVersion)
    case unknown

    /// The oldest server the SDK is meant for, and the one its tests run against.
    public static let requiredVersion = ServerVersion(0, 1, 54)

    /// Until 1.0 the server raises its minor version for a breaking change.
    public init(_ version: ServerVersion?) {
        guard let version else { self = .unknown; return }
        let required = Self.requiredVersion
        if version < required {
            self = .serverOutdated(version)
        } else if (version.major, version.minor) > (required.major, required.minor) {
            self = .sdkOutdated(version)
        } else {
            self = .compatible
        }
    }
}

/// What a server says about itself, without signing in.
public struct ServerHealth: Decodable, Equatable, Sendable {
    public let service: String
    public let version: String
    public let database: String

    public var isLoopbackServer: Bool { service == "training-api" }
    public var isDatabaseAvailable: Bool { database.lowercased() == "ok" }
    public var compatibility: ServerCompatibility { ServerCompatibility(ServerVersion(version)) }
}
