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
        XCTAssertEqual(DistributionChannelMiddleware.headerFieldName.rawName, "X-Distribution-Channel")
    }

    func testMiddlewareAddsTheChannelAsHeader() async throws {
        let sent = try await intercept(with: DistributionChannelMiddleware(channel: .beta))

        XCTAssertEqual(sent.headerFields[DistributionChannelMiddleware.headerFieldName], "beta")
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

        let requests = await transport.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.headerFields[DistributionChannelMiddleware.headerFieldName], "development")
    }

    /// Other apps that use the package and give no channel keep sending the requests they sent before.
    func testStudyClientSendsNoChannelWithoutOne() async throws {
        let transport = RecordingTransport()
        let client = Client(baseURL: URL(string: "https://example.invalid")!, apiKey: nil, transport: transport)

        _ = try await client.showStudyConfiguration(path: .init(studyIdentifier: "study-123"))

        let requests = await transport.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertNil(request.headerFields[DistributionChannelMiddleware.headerFieldName])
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

        let requests = await transport.requests
        let baseURLs = await transport.baseURLs
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(baseURLs.first, URL(string: "https://research.example.com")!)
        XCTAssertEqual(request.headerFields[HTTPField.Name("X-API-Key")!], "secret")
        XCTAssertEqual(request.headerFields[DistributionChannelMiddleware.headerFieldName], "beta")
    }

    func testRemoteEnrollmentServiceFromUploadConfigurationSendsItsChannel() async throws {
        let transport = RecordingTransport(
            responseStatus: .notFound,
            responseBody: #"{"message":"Study not found."}"#
        )
        let configuration = UploadConfiguration(
            serverURL: URL(string: "https://research.example.com")!,
            uploadFrequency: 60,
            apiKey: "secret",
            distributionChannel: .beta
        )
        let study = Study(
            studyIdentifier: "study-123",
            studyInformation: StudyInformation(
                title: "Test",
                subtitle: "Test",
                contactEmail: "test@example.com",
                image: nil
            ),
            uploadConfiguration: configuration,
            introductorySurveyURL: URL(string: "https://example.com/intro")!
        )

        let service = RemoteEnrollmentService(uploadConfiguration: configuration, transport: transport)
        try await service.enroll(study: study)

        let requests = await transport.requests
        let baseURLs = await transport.baseURLs
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(baseURLs.first, URL(string: "https://research.example.com")!)
        XCTAssertEqual(request.headerFields[HTTPField.Name("X-API-Key")!], "secret")
        XCTAssertEqual(request.headerFields[DistributionChannelMiddleware.headerFieldName], "beta")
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

/// Records each request and answers with a configurable JSON response.
private actor RecordingTransport: ClientTransport {

    private let responseStatus: HTTPResponse.Status
    private let responseBody: String
    private var recorded: [(request: HTTPRequest, baseURL: URL)] = []

    init(
        responseStatus: HTTPResponse.Status = .ok,
        responseBody: String = #"{"data":{"study_identifier":"study-123","is_available":false}}"#
    ) {
        self.responseStatus = responseStatus
        self.responseBody = responseBody
    }

    var requests: [HTTPRequest] {
        recorded.map(\.request)
    }

    var baseURLs: [URL] {
        recorded.map(\.baseURL)
    }

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        recorded.append((request, baseURL))

        var response = HTTPResponse(status: responseStatus)
        response.headerFields[.contentType] = "application/json"

        return (response, HTTPBody(responseBody))
    }

}
