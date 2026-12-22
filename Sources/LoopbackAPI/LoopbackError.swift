import Foundation

/// What can go wrong between an app and a Loopback Server.
///
/// The descriptions are English and meant for a log or a first version of an
/// app. Switch over the cases to show texts of your own.
public enum LoopbackError: Error, Equatable, Sendable {
    /// No answer from the server. Worth trying again later.
    case unreachable(URLError.Code)
    /// The token is no longer valid: sign in again.
    case unauthorized
    /// Signing in with a wrong username or password.
    case invalidCredentials
    /// Too many attempts to sign in. The server allows a few per minute.
    case rateLimited
    /// The code from a QR code was used already, has expired or never existed.
    case pairingCodeRejected
    /// The code signed in to another account than the QR code named.
    case pairingAccountMismatch
    /// Something answered, and it is not a Loopback Server.
    case notALoopbackServer
    /// The server is up and its database is not.
    case databaseUnavailable
    /// The address sends requests on to another one. The SDK does not follow,
    /// because the token would travel along. Sign in with this address instead.
    case redirected(to: URL)
    /// The server refused. `detail` is its own explanation, when it gave one.
    case server(status: Int, detail: String?)
    /// The answer could not be read. A server that is too old for an endpoint
    /// also ends here: it answers an unknown address with its web page.
    case unexpectedResponse(String)
    /// The address is not an http or https address.
    case invalidAddress
    /// The token could not be kept in the Keychain (an `OSStatus`).
    case keychain(Int32)

    /// Trying the same request again later can help.
    public var isTemporary: Bool {
        switch self {
        case .unreachable, .rateLimited, .databaseUnavailable: true
        case .server(let status, _): status >= 500
        default: false
        }
    }
}

extension LoopbackError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreachable: "The server can't be reached."
        case .unauthorized: "The session has expired. Sign in again."
        case .invalidCredentials: "Incorrect username or password."
        case .rateLimited: "Too many attempts. Wait a minute and try again."
        case .pairingCodeRejected: "That code has expired or was already used."
        case .pairingAccountMismatch: "That code belongs to a different account than it says."
        case .notALoopbackServer: "That address isn't a Loopback Server."
        case .databaseUnavailable: "The server is up but its database is unavailable."
        case .redirected(let url): "This address redirects to \(url.absoluteString). Use that address instead."
        case .server(let status, let detail): detail ?? "The server answered with status \(status)."
        case .unexpectedResponse: "The server's answer could not be read. It may need an update."
        case .invalidAddress: "That is not a server address."
        case .keychain(let status): "The sign-in could not be saved (\(status))."
        }
    }
}
