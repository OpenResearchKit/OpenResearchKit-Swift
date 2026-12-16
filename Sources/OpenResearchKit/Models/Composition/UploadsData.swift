//
//  UploadsData.swift
//  OpenResearchKit
//
//  Created by Lennart Fischer on 15.09.25.
//

import Foundation
import OSLog

public protocol UploadsStudyData: GeneralStudy {
    
    var uploadConfiguration: UploadConfiguration { get }
    
    /// Creates a snapshot when one is due, then uploads all pending data.
    func uploadIfNecessary()
    
    /// Whether a new snapshot of the study data is due. Uploading pending data does not depend on it.
    func shouldCreateSnapshot() -> Bool
    
    func appendNewJSONObjects(newObjects: [[String: JSONConvertible]])
    
    func studyDirectory(type: StudyDataDirectoryType) -> URL
    
    func uploadRemainingPendingFiles() async throws
    
}
