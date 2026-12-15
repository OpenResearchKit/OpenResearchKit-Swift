//
//  Client+StudyAPI.swift
//  OpenResearchKit
//
//  Created by OpenResearchKit on 30.04.26.
//

import Foundation
import OpenAPIRuntime
import OpenAPIURLSession

public extension Client {

    /// - Parameter distributionChannel: Sent with every request. Without one, requests carry no channel
    ///   and the study backend answers them as `production` requests.
    init(
        baseURL serverURL: URL,
        apiKey: String?,
        distributionChannel: DistributionChannel? = nil,
        transport: any ClientTransport = URLSessionTransport()
    ) {
        var middlewares: [any ClientMiddleware] = [
            AcceptLanguageMiddleware(),
            GeneratedHeaderParameterDecodingMiddleware(),
        ]
        
        if let distributionChannel {
            middlewares.append(DistributionChannelMiddleware(channel: distributionChannel))
        }
        
        if let apiKey {
            middlewares.append(APIKeyMiddleware(apiKey: apiKey))
        }
        
        self.init(
            serverURL: serverURL,
            configuration: .init(dateTranscoder: .iso8601WithFractionalSeconds),
            transport: transport,
            middlewares: middlewares
        )
    }
    
    /// The client the studies use by default: the server, API key and channel of the upload configuration.
    init(
        uploadConfiguration: UploadConfiguration,
        transport: any ClientTransport = URLSessionTransport()
    ) {
        self.init(
            baseURL: uploadConfiguration.serverURL,
            apiKey: uploadConfiguration.apiKey,
            distributionChannel: uploadConfiguration.distributionChannel,
            transport: transport
        )
    }
    
}
