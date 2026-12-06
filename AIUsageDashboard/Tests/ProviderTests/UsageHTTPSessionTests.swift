import XCTest
@testable import AIUsageDashboardCore

final class UsageHTTPSessionTests: XCTestCase {
    func testSessionHasNoDiskCacheOrCookieStore() {
        let session = UsageHTTPSession.make()
        defer { session.invalidateAndCancel() }
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertEqual(session.configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(UsageHTTPSession.userAgent.hasPrefix("Tokei/"))
    }

    func testRedirectDelegateRejectsCrossHostAndDowngrade() throws {
        for destination in ["https://second.test/end", "http://first.test/end"] {
            try assertRedirectRefused(from: "https://first.test/start", to: destination)
        }
    }

    func testSameHostDifferentPortRedirectIsRefused() throws {
        for (source, destination) in [
            ("https://first.test/start", "https://first.test:8443/end"),
            ("https://first.test:8443/start", "https://first.test:9443/end")
        ] {
            try assertRedirectRefused(from: source, to: destination)
        }
    }

    func testSameHostHTTPSRedirectIsFollowed() async throws {
        let session = UsageHTTPSession.make(protocolClasses: [RedirectUsageProtocol.self])
        defer { session.invalidateAndCancel() }
        for origin in ["https://first.test", "https://first.test:8443"] {
            let source = try XCTUnwrap(URL(string: origin + "/start"))
            let completed = expectation(description: "Followed redirect from \(origin)")
            session.dataTask(with: source) { _, response, error in
                XCTAssertNil(error)
                XCTAssertEqual(response?.url?.absoluteString, origin + "/end")
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                completed.fulfill()
            }.resume()
            await fulfillment(of: [completed], timeout: 5)
        }
    }

    private func assertRedirectRefused(from source: String, to destination: String) throws {
        // A custom URLProtocol has no callback for a refused redirect.
        let session = UsageHTTPSession.make()
        defer { session.invalidateAndCancel() }
        let delegate = try XCTUnwrap(session.delegate as? URLSessionTaskDelegate)
        let originalURL = try XCTUnwrap(URL(string: source))
        let destinationURL = try XCTUnwrap(URL(string: destination))
        var original = URLRequest(url: originalURL)
        original.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        let task = session.dataTask(with: original)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: originalURL, statusCode: 302, httpVersion: nil, headerFields: ["Location": destination]
        ))
        let decision = expectation(description: "Redirect decision for \(destination)")
        delegate.urlSession?(
            session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: destinationURL)
        ) { request in
            XCTAssertNil(request, "Expected the session to refuse the redirect to \(destination)")
            decision.fulfill()
        }
        wait(for: [decision], timeout: 1)
    }
}

private final class RedirectUsageProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/start" {
            let destination = url.deletingLastPathComponent().appendingPathComponent("end")
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": destination.absoluteString])!
            // The redirected request delivers the final response.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
        } else {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}
