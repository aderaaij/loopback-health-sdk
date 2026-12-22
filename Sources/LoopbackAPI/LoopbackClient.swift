import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Talks to one Loopback Server for one account.
///
/// Most apps get one from `LoopbackSession`, which signs in and keeps the
/// token. The requests are in the extensions of this type, grouped by what
/// they are about; `send` reaches any endpoint that has no method yet.
public actor LoopbackClient {
    /// Something the app may want to act on, whichever request it came from.
    public enum Event: Sendable, Equatable {
        /// The server no longer accepts the token.
        case unauthorized
        /// The server answers http with a redirect to https on the same host,
        /// and the client now uses that address.
        case addressUpgraded(from: URL, to: URL)
    }

    public enum Method: String, Sendable {
        case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE"
    }

    public struct Response: Sendable {
        public let data: Data
        public let status: Int
    }

    public private(set) var server: URL
    public private(set) var fallback: URL?
    private var token: String?
    private let userAgent: String
    private let transport: any LoopbackTransport
    private let onEvent: (@Sendable (Event) -> Void)?
    /// Set when only the fallback answered; the main address gets another
    /// chance after a while.
    private var preferFallbackUntil: Date?

    /// - Parameters:
    ///   - server: the address of the server, as `ServerAddress.parse` gives it.
    ///   - fallback: a second address of the same server, tried when the first
    ///     can't be reached: a public one next to one on the home network, say.
    ///     The token is sent there too, so it has to be the athlete's own server.
    ///   - token: leave out for the requests that need none.
    ///   - app: the name and version of your app. The athlete sees it in the
    ///     dashboard next to the token.
    ///   - onEvent: called on no particular thread.
    public init(
        server: URL,
        fallback: URL? = nil,
        token: String? = nil,
        app: AppIdentity = .current,
        transport: any LoopbackTransport = URLSessionTransport(),
        onEvent: (@Sendable (Event) -> Void)? = nil
    ) {
        self.onEvent = onEvent
        self.server = server
        self.fallback = fallback
        self.token = token
        self.userAgent = app.userAgent
        self.transport = transport
    }

    public func setFallback(_ url: URL?) {
        fallback = url
        preferFallbackUntil = nil
    }

    func setToken(_ token: String?) {
        self.token = token
    }

    // MARK: - Any request

    /// Sends a request to any endpoint, for those the SDK has no method for.
    ///
    /// - Parameters:
    ///   - path: without a leading slash, as in "api/shoes".
    ///   - accepting: statuses outside 200...299 to return instead of throw.
    ///   - repeatable: sending it twice does no harm. Then a request that
    ///     timed out is sent again to the fallback address. By default true
    ///     for everything but POST.
    @discardableResult
    public func send(
        _ method: Method,
        _ path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        accepting: Set<Int> = [],
        repeatable: Bool? = nil,
        timeout: TimeInterval = 60
    ) async throws -> Response {
        try await perform(
            method, path, query: query, body: body, accepting: accepting,
            repeatable: repeatable ?? (method != .post), timeout: timeout
        )
    }

    /// The same, with the answer read as `Value`.
    public func value<Value: Decodable & Sendable>(
        _ method: Method,
        _ path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        repeatable: Bool? = nil,
        as type: Value.Type = Value.self
    ) async throws -> Value {
        try decode(await send(method, path, query: query, body: body, repeatable: repeatable))
    }

    func list<Element: Decodable & Sendable>(
        _ path: String, query: [String: String] = [:]
    ) async throws -> [Element] {
        try await value(.get, path, query: query, as: LossyList<Element>.self).elements
    }

    func decode<Value: Decodable>(_ response: Response) throws -> Value {
        do {
            return try LoopbackJSON.decoder().decode(Value.self, from: response.data)
        } catch {
            throw LoopbackError.unexpectedResponse(Self.summary(of: error))
        }
    }

    nonisolated func encode(_ value: some Encodable) throws -> Data {
        try LoopbackJSON.encoder().encode(value)
    }

    /// Where reading went wrong, without the value that was there: it can be
    /// health data, and errors end up in logs.
    private static func summary(of error: any Error) -> String {
        func place(_ context: DecodingError.Context) -> String {
            context.codingPath.map(\.stringValue).joined(separator: ".")
        }
        return switch error as? DecodingError {
        case .keyNotFound(let key, let context): "missing \(key.stringValue) in \(place(context))"
        case .typeMismatch(_, let context), .valueNotFound(_, let context): "unexpected value at \(place(context))"
        case .dataCorrupted(let context): "unreadable at \(place(context))"
        default: "unreadable"
        }
    }

    // MARK: - Engine

    /// `signalsUnauthorized` is off where a 401 says nothing about the
    /// session: signing in, and signing out.
    @discardableResult
    func perform(
        _ method: Method,
        _ path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        accepting: Set<Int> = [],
        repeatable: Bool,
        timeout: TimeInterval = 60,
        authenticated: Bool = true,
        signalsUnauthorized: Bool = true
    ) async throws -> Response {
        let fallbackFirst = fallback != nil && (preferFallbackUntil.map { $0 > Date() } ?? false)
        var bases = [server, fallback].compactMap { $0 }
        if fallbackFirst { bases.reverse() }

        for (index, base) in bases.enumerated() {
            do {
                let response = try await exchange(
                    method, path, query: query, body: body, on: base, timeout: timeout, authenticated: authenticated
                )
                if index > 0 { preferFallbackUntil = fallbackFirst ? nil : Date().addingTimeInterval(300) }
                return try check(
                    response, accepting: accepting, signalsUnauthorized: authenticated && signalsUnauthorized
                )
            } catch let error as URLError {
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
                let isLast = index == bases.count - 1
                if isLast || !Self.canMoveOn(after: error.code, repeatable: repeatable) {
                    throw LoopbackError.unreachable(error.code)
                }
            }
        }
        throw LoopbackError.unreachable(.unknown)
    }

    /// Whether the other address may be tried. When the connection was never
    /// made the server has seen nothing. After a timeout or a lost connection
    /// it may have done the work already.
    private static func canMoveOn(after code: URLError.Code, repeatable: Bool) -> Bool {
        switch code {
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed:
            true
        case .timedOut, .networkConnectionLost:
            repeatable
        default:
            false
        }
    }

    private func exchange(
        _ method: Method, _ path: String, query: [String: String], body: Data?,
        on base: URL, timeout: TimeInterval, authenticated: Bool
    ) async throws -> Response {
        var base = base
        var url = Self.url(base, path, query)
        for _ in 0..<5 {
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = method.rawValue
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if authenticated, let token {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let (data, http) = try await transport.send(request)
            guard [301, 302, 307, 308].contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: location, relativeTo: url)?.absoluteURL else {
                return Response(data: data, status: http.statusCode)
            }
            switch Self.redirect(from: url, to: target) {
            case .sameOrigin:
                url = target
            case .upgrade:
                // Only a redirect that keeps the path says the whole server
                // is over there.
                if target.path == url.path, let secure = Self.secured(base, like: target) {
                    adopt(secure, inPlaceOf: base)
                    base = secure
                }
                url = target
            case .elsewhere:
                throw LoopbackError.redirected(to: Self.base(of: target, for: path))
            }
        }
        throw LoopbackError.unexpectedResponse("too many redirects")
    }

    private enum Redirect { case sameOrigin, upgrade, elsewhere }

    /// A token may follow a redirect within the server, and from http to https
    /// on the same host. Anywhere else is for the athlete to decide.
    private static func redirect(from: URL, to: URL) -> Redirect {
        guard let host = from.host()?.lowercased(), host == to.host()?.lowercased(),
              let old = from.scheme?.lowercased(), let new = to.scheme?.lowercased() else { return .elsewhere }
        func port(_ url: URL, _ scheme: String) -> Int { url.port ?? (scheme == "https" ? 443 : 80) }
        if old == new, port(from, old) == port(to, new) { return .sameOrigin }
        return old == "http" && new == "https" ? .upgrade : .elsewhere
    }

    private static func secured(_ base: URL, like target: URL) -> URL? {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.scheme = "https"
        parts?.port = target.port
        return parts?.url
    }

    /// The address to suggest: without the request's own path when the
    /// redirect kept it, else only the host.
    private static func base(of target: URL, for path: String) -> URL {
        guard var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return target }
        parts.query = nil
        parts.fragment = nil
        parts.path = parts.path.hasSuffix("/" + path) ? String(parts.path.dropLast(path.count + 1)) : ""
        return parts.url ?? target
    }

    private func adopt(_ secure: URL, inPlaceOf old: URL) {
        if server == old { server = secure }
        if fallback == old { fallback = secure }
        onEvent?(.addressUpgraded(from: old, to: secure))
    }

    private static func url(_ base: URL, _ path: String, _ query: [String: String]) -> URL {
        var url = base.appending(path: path)
        guard !query.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // A "+" is left alone by URLComponents and read as a space by the server.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        url = parts.url ?? url
        return url
    }

    private func check(_ response: Response, accepting: Set<Int>, signalsUnauthorized: Bool) throws -> Response {
        if (200...299).contains(response.status) || accepting.contains(response.status) { return response }
        if response.status == 401 {
            if signalsUnauthorized { onEvent?(.unauthorized) }
            throw LoopbackError.unauthorized
        }
        if response.status == 429 { throw LoopbackError.rateLimited }
        struct Refusal: Decodable { let detail: String }
        let detail = try? JSONDecoder().decode(Refusal.self, from: response.data).detail
        throw LoopbackError.server(status: response.status, detail: detail)
    }
}

/// Your app, as the server's dashboard names it next to its token.
public struct AppIdentity: Sendable, Equatable {
    public let name: String
    public let version: String

    public init(name: String, version: String) {
        self.name = name
        self.version = version
    }

    /// Read from the app's Info.plist.
    public static var current: AppIdentity {
        func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }
        return AppIdentity(
            name: info("CFBundleDisplayName") ?? info("CFBundleName") ?? "App",
            version: info("CFBundleShortVersionString") ?? "0"
        )
    }

    var userAgent: String {
        // A header takes plain ASCII, and a space ends the product name.
        func token(_ text: String) -> String {
            let kept = text.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) ? $0 : "-" }
            return kept.isEmpty ? "App" : String(kept)
        }
        return "\(token(name))/\(token(version)) LoopbackHealthSDK/\(LoopbackSDK.version)"
    }
}
