import Foundation
import Testing

@testable import DShift

/// Serves canned responses to `URLSession.shared` for one made-up host, so nothing reaches the network.
private final class StubServer: URLProtocol {
    static let host = "stub.dshift.invalid"

    /// The path picks the status and the query carries the body, so tests share no state.
    static func request(status: Int, body: String) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.path = "/\(status)"
        components.queryItems = [URLQueryItem(name: "body", value: body)]
        return URLRequest(url: try #require(components.url))
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let status = Int(url.lastPathComponent),
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        else { return }
        let body = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // One byte at a time, so events and multi-byte characters are split across reads.
        for byte in Data(body.utf8) { client?.urlProtocol(self, didLoad: Data([byte])) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct ServerSentEventsTests {
    init() { URLProtocol.registerClass(StubServer.self) }

    private func texts(status: Int = 200, body: String) async throws -> [String] {
        let request = try StubServer.request(status: status, body: body)
        let stream = ServerSentEvents.stream(
            { request }, httpError: { ClaudeError.http(status: $0, body: $1) },
            parse: { line -> [String] in try ServerSentEvents.payload(line).map { [$0["t"] as? String ?? "?"] } ?? [] })
        var texts: [String] = []
        for try await text in stream { texts.append(text) }
        return texts
    }

    @Test func readsEventsAndSkipsEverythingElse() async throws {
        let body = "event: a\ndata: {\"t\":\"héllo 👋\"}\n\n: comment\n\ndata: {\"t\":\"two\"}\r\n\r\n"
        #expect(try await texts(body: body) == ["héllo 👋", "two"])
        #expect(try await texts(body: "") == [])
    }

    @Test func httpErrorsCarryTheResponseBody() async throws {
        let error = await #expect(throws: ClaudeError.self) {
            _ = try await texts(status: 401, body: #"{"error":"invalid x-api-key"}"#)
        }
        #expect(error?.localizedDescription == #"HTTP 401: {"error":"invalid x-api-key"}"#)
    }

    @Test func malformedEventsEndTheStreamWithAnError() async {
        await #expect(throws: (any Error).self) { _ = try await texts(body: "data: {\"t\":\"one\"}\ndata: {oops\n") }
    }

    @Test func aRequestThatCannotBeBuiltFailsTheStream() async {
        let stream = ServerSentEvents.stream(
            { throw ClaudeError.missingAPIKey }, httpError: { _, _ in ClaudeError.missingAPIKey },
            parse: { [$0] })
        await #expect(throws: ClaudeError.self) { for try await _ in stream {} }
    }
}
