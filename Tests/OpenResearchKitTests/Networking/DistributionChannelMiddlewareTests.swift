//
//  DistributionChannelMiddlewareTests.swift
//  OpenResearchKit
//

import Foundation
import HTTPTypes
import OpenAPIRuntime
import XCTest
@testable import OpenResearchKit

final class DistributionChannelMiddlewareTests: XCTestCase {

    override func tearDown() {
        DistributionChannel.current = nil
        super.tearDown()
    }

    func testHeaderValuesAreTheOnesTheStudyBackendKnows() {
        XCTAssertEqual(DistributionChannel.production.rawValue, "production")
        XCTAssertEqual(DistributionChannel.beta.rawValue, "beta")
        XCTAssertEqual(DistributionChannel.development.rawValue, "development")
        XCTAssertEqual(DistributionChannel.headerFieldName.rawName, "X-Distribution-Channel")
    }

    func testMiddlewareAddsTheChannelAsHeader() async throws {
        let middleware = DistributionChannelMiddleware(channel: { .beta })

        let sent = try await intercept(with: middleware)

        XCTAssertEqual(sent.headerFields[DistributionChannel.headerFieldName], "beta")
    }

    /// Other apps that use the package and set no channel keep sending the requests they sent before.
    func testMiddlewareLeavesTheRequestAloneWithoutAChannel() async throws {
        let middleware = DistributionChannelMiddleware(channel: { nil })

        let sent = try await intercept(with: middleware)

        XCTAssertNil(sent.headerFields[DistributionChannel.headerFieldName])
    }

    func testStudyClientSendsTheChannelTheAppSet() async throws {
        DistributionChannel.current = .development
        let transport = RecordingTransport()

        _ = try await makeStudyClient(transport: transport).showStudyConfiguration(
            path: .init(studyIdentifier: "study-123")
        )

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.headerFields[DistributionChannel.headerFieldName], "development")
    }

    /// The channel is read for each request: the app can set it after a client was created.
    func testStudyClientReadsTheChannelForEachRequest() async throws {
        let transport = RecordingTransport()
        let client = makeStudyClient(transport: transport)

        _ = try await client.showStudyConfiguration(path: .init(studyIdentifier: "study-123"))
        DistributionChannel.current = .production
        _ = try await client.showStudyConfiguration(path: .init(studyIdentifier: "study-123"))

        XCTAssertEqual(
            transport.requests.map { $0.headerFields[DistributionChannel.headerFieldName] },
            [nil, "production"]
        )
    }

    // MARK: - Helpers

    private func makeStudyClient(transport: RecordingTransport) -> Client {
        Client(baseURL: URL(string: "https://example.invalid")!, apiKey: nil, transport: transport)
    }

    private func intercept(with middleware: DistributionChannelMiddleware) async throws -> HTTPRequest {
        var sent: HTTPRequest?

        _ = try await middleware.intercept(
            HTTPRequest(method: .get, scheme: "https", authority: "example.invalid", path: "/"),
            body: nil,
            baseURL: URL(string: "https://example.invalid")!,
            operationID: "test"
        ) { request, body, _ in
            sent = request
            return (HTTPResponse(status: .ok), body)
        }

        return try XCTUnwrap(sent)
    }

}

/// Records each request and answers with a study configuration that is not available.
private final class RecordingTransport: ClientTransport, @unchecked Sendable {

    private let lock = NSLock()
    private var recorded: [HTTPRequest] = []

    var requests: [HTTPRequest] {
        lock.withLock { recorded }
    }

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        lock.withLock { recorded.append(request) }

        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"

        return (
            response,
            HTTPBody(#"{"data":{"study_identifier":"study-123","is_available":false}}"#)
        )
    }

}
