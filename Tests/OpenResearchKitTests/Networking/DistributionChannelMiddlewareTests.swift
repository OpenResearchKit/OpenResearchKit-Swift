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

    func testHeaderValuesAreTheOnesTheStudyBackendKnows() {
        XCTAssertEqual(DistributionChannel.production.rawValue, "production")
        XCTAssertEqual(DistributionChannel.beta.rawValue, "beta")
        XCTAssertEqual(DistributionChannel.development.rawValue, "development")
        XCTAssertEqual(DistributionChannel.headerFieldName.rawName, "X-Distribution-Channel")
    }

    func testMiddlewareAddsTheChannelAsHeader() async throws {
        let sent = try await intercept(with: DistributionChannelMiddleware(channel: .beta))

        XCTAssertEqual(sent.headerFields[DistributionChannel.headerFieldName], "beta")
    }

    func testStudyClientSendsTheChannelItWasGiven() async throws {
        let transport = RecordingTransport()
        let client = Client(
            baseURL: URL(string: "https://example.invalid")!,
            apiKey: nil,
            distributionChannel: .development,
            transport: transport
        )

        _ = try await client.showStudyConfiguration(path: .init(studyIdentifier: "study-123"))

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.headerFields[DistributionChannel.headerFieldName], "development")
    }

    /// Other apps that use the package and give no channel keep sending the requests they sent before.
    func testStudyClientSendsNoChannelWithoutOne() async throws {
        let transport = RecordingTransport()
        let client = Client(baseURL: URL(string: "https://example.invalid")!, apiKey: nil, transport: transport)

        _ = try await client.showStudyConfiguration(path: .init(studyIdentifier: "study-123"))

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertNil(request.headerFields[DistributionChannel.headerFieldName])
    }

    /// The default client factories of the studies build their clients from the upload configuration.
    func testClientFromUploadConfigurationUsesItsServerAPIKeyAndChannel() async throws {
        let transport = RecordingTransport()
        let configuration = UploadConfiguration(
            serverURL: URL(string: "https://research.example.com")!,
            uploadFrequency: 60,
            apiKey: "secret",
            distributionChannel: .beta
        )

        _ = try await Client(uploadConfiguration: configuration, transport: transport)
            .showStudyConfiguration(path: .init(studyIdentifier: "study-123"))

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(transport.baseURLs.first, URL(string: "https://research.example.com")!)
        XCTAssertEqual(request.headerFields[HTTPField.Name("X-API-Key")!], "secret")
        XCTAssertEqual(request.headerFields[DistributionChannel.headerFieldName], "beta")
    }

    func testUploadConfigurationHasNoChannelUnlessGivenOne() {
        let configuration = UploadConfiguration(
            serverURL: URL(string: "https://research.example.com")!,
            uploadFrequency: 60,
            apiKey: "secret"
        )

        XCTAssertNil(configuration.distributionChannel)
    }

    // MARK: - Helpers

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
    private var recorded: [(request: HTTPRequest, baseURL: URL)] = []

    var requests: [HTTPRequest] {
        lock.withLock { recorded.map(\.request) }
    }

    var baseURLs: [URL] {
        lock.withLock { recorded.map(\.baseURL) }
    }

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        lock.withLock { recorded.append((request, baseURL)) }

        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"

        return (
            response,
            HTTPBody(#"{"data":{"study_identifier":"study-123","is_available":false}}"#)
        )
    }

}
