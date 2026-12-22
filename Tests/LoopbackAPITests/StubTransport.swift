import Foundation
import Synchronization
@testable import LoopbackAPI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers requests from a closure and remembers them.
final class StubTransport: LoopbackTransport {
    typealias Answer = @Sendable (URLRequest) throws -> (Int, [String: String], String)
    private let answer: Answer
    private let seen = Mutex<[URLRequest]>([])

    init(_ answer: @escaping Answer) { self.answer = answer }

    var requests: [URLRequest] { seen.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        seen.withLock { $0.append(request) }
        let (status, headers, body) = try answer(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers
        )!
        return (Data(body.utf8), response)
    }
}

extension URLRequest {
    var token: String? { value(forHTTPHeaderField: "Authorization") }
    var json: JSONValue? { httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
}

let home = URL(string: "http://home.test:8001")!
let away = URL(string: "https://away.test")!
let testApp = AppIdentity(name: "My Run App", version: "1.2")
let healthy = #"{"service":"training-api","version":"0.1.54","database":"ok"}"#
let sofia = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","username":"sofia","displayName":"Sofia","role":"athlete"}"#
let login = #"{"token":"fresh","tokenId":"7F9619FF-8B86-D011-B42D-00C04FC964FF","user":\#(sofia)}"#
