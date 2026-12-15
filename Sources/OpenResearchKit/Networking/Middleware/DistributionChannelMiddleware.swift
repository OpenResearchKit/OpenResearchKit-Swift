//
//  DistributionChannelMiddleware.swift
//  OpenResearchKit
//

import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Adds the channel the app was installed from to every request to the study backend.
public struct DistributionChannelMiddleware {

    static let headerFieldName = HTTPField.Name("X-Distribution-Channel")!

    private let channel: DistributionChannel

    public init(channel: DistributionChannel) {
        self.channel = channel
    }

}

extension DistributionChannelMiddleware: ClientMiddleware {

    public func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[Self.headerFieldName] = channel.rawValue

        return try await next(request, body, baseURL)
    }

}
