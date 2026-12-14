//
//  UploadError.swift
//  OpenResearchKit
//
//  Created by Lennart Fischer on 01.05.26.
//


import Foundation
import OSLog
import OpenAPIRuntime
import OpenAPIURLSession

public enum UploadError: Error {

    case fileReadFailed(Error)
    case networkingError(Error)
    case missingClient

    case alreadyUploading

    case invalidResponse
    case httpStatus(Int)
    case serverRejected(String?)

    /// Whether the server permanently rejected the upload, so retrying immediately will not help.
    internal var isPermanentServerRejection: Bool {
        switch self {
        case .httpStatus(let status):
            return (400..<500).contains(status) && status != 408 && status != 429
        case .serverRejected:
            return true
        case .fileReadFailed, .networkingError, .missingClient, .alreadyUploading, .invalidResponse:
            return false
        }
    }
}