//
//  UploadConfiguration.swift
//  OpenResearchKit
//
//  Created by Lennart Fischer on 28.08.25.
//


import Foundation

public struct UploadConfiguration: Sendable, Equatable {

    public let uploadFrequency: TimeInterval
    public let serverURL: URL
    public let apiKey: String?
    /// Sent with every request of the study. `nil` sends none, and the study backend answers as for `production`.
    public let distributionChannel: DistributionChannel?

    public init(
        serverURL: URL,
        uploadFrequency: TimeInterval,
        apiKey: String,
        distributionChannel: DistributionChannel? = nil
    ) {
        self.uploadFrequency = uploadFrequency
        self.serverURL = serverURL
        self.apiKey = apiKey
        self.distributionChannel = distributionChannel
    }
    
    func isUploadDue(lastUpload: Date) -> Bool {
        if abs(lastUpload.timeIntervalSinceNow) > self.uploadFrequency {
            return true
        }
        return false
    }

}
