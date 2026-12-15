//
//  DistributionChannelMiddleware.swift
//  OpenResearchKit
//

import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Adds the channel the app was installed from to every request to the study backend.
public struct DistributionChannelMiddleware {

    private let channel: () -> DistributionChannel?

    /// - Parameter channel: Read for each request. Defaults to the channel the app set in `DistributionChannel.current`.
    public init(channel: @escaping () -> DistributionChannel? = { DistributionChannel.current }) {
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
        // Without a channel the request stays as it was, so apps that set none send what they always sent.
        guard let channel = channel() else {
            return try await next(request, body, baseURL)
        }

        var request = request
        request.headerFields[DistributionChannel.headerFieldName] = channel.rawValue

        return try await next(request, body, baseURL)
    }

}
