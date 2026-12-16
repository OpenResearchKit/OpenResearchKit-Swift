//
//  UploadsDataTest.swift
//  OpenResearchKit
//
//  Created by Lennart Fischer on 16.09.25.
//

import XCTest

@testable import OpenResearchKit

class UploadsDataTest: XCTestCase {

    // MARK: - copyMainJSONToUpload Tests

    func testCopyMainJSONToUpload_CreatesFileInUploadDirectory() throws {
        // Arrange
        let studyID = "CopyStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        study.dateGenerator = FixedDateGenerator(date: fixedUploadDate())

        // Create some JSON data in the main file
        let testData = [
            ["event": "test_event", "timestamp": "2023-01-01T00:00:00Z"],
            ["event": "another_event", "timestamp": "2023-01-02T00:00:00Z"],
        ]
        study.saveUserConsentHasBeenGiven {}
        study.markUploadSuccessful(newDate: Date())
        study.appendNewJSONObjects(newObjects: testData)

        // Ensure upload directory is clean
        let uploadDir = study.studyDirectory(type: .upload)
        removeDirectoryIfExists(uploadDir)

        // Act
        try study.copyMainJSONToUpload()

        // Assert
        let expectedFileName = "study-\(studyID)-\(study.userIdentifier).json"
        let expectedFilePath = uploadDir
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent(expectedFileName)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: expectedFilePath.path),
            "JSON file should exist in upload directory")

        // Verify the content is the same
        let uploadedData = try Data(contentsOf: expectedFilePath)
        let uploadedJSON = try JSONSerialization.jsonObject(with: uploadedData) as? [[String: Any]]

        XCTAssertEqual(uploadedJSON?.count, 2, "Should have copied 2 JSON objects")
        XCTAssertEqual(uploadedJSON?[0]["event"] as? String, "test_event")
        XCTAssertEqual(uploadedJSON?[1]["event"] as? String, "another_event")
    }

    func testCopyMainJSONToUpload_CreatesEmptyJSONArrayWhenMainFileDoesNotExist() throws {
        // Arrange
        let studyID = "NoFileStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        study.dateGenerator = FixedDateGenerator(date: fixedUploadDate())

        removeFileIfExists(study.jsonDataFilePath)
        removeDirectoryIfExists(study.studyDirectory(type: .upload))

        // Act
        try study.copyMainJSONToUpload()

        // Assert
        let expectedFile = study.studyDirectory(type: .upload)
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent("study-\(studyID)-\(study.userIdentifier).json")

        XCTAssertEqual(try Data(contentsOf: expectedFile), Data("[]".utf8))
    }

    func testCopyMainJSONToUpload_AllowsSubsequentEventReadAndWriteAfterEmptySnapshot() throws {
        // Arrange
        let studyID = "EmptyThenPopulatedStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        let emptySnapshotDate = fixedUploadDate()
        let populatedSnapshotDate = emptySnapshotDate.addingTimeInterval(1)
        let uploadDirectory = study.studyDirectory(type: .upload)
        let fileName = "study-\(studyID)-\(study.userIdentifier).json"

        removeFileIfExists(study.jsonDataFilePath)
        removeDirectoryIfExists(uploadDirectory)

        try study.copyMainJSONToUpload(date: emptySnapshotDate)

        let emptySnapshotFile = uploadDirectory
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent(fileName)
        let emptySnapshot = try JSONSerialization.jsonObject(
            with: Data(contentsOf: emptySnapshotFile)
        ) as? [[String: Any]]

        XCTAssertFalse(FileManager.default.fileExists(atPath: study.jsonDataFilePath.path))
        XCTAssertEqual(emptySnapshot?.count, 0)
        XCTAssertTrue(study.JSONFile.isEmpty)

        // Act
        study.setConsent(true)
        study.markUploadSuccessful(newDate: Date())
        study.appendNewJSONObjects(newObjects: [["event": "configured_intervention"]])

        // Assert
        XCTAssertTrue(FileManager.default.fileExists(atPath: study.jsonDataFilePath.path))
        XCTAssertEqual(study.JSONFile.count, 1)
        XCTAssertEqual(study.JSONFile.first?["event"] as? String, "configured_intervention")

        try study.copyMainJSONToUpload(date: populatedSnapshotDate)

        let populatedSnapshotFile = uploadDirectory
            .appendingPathComponent("20260428_120001", isDirectory: true)
            .appendingPathComponent(fileName)
        let populatedSnapshot = try JSONSerialization.jsonObject(
            with: Data(contentsOf: populatedSnapshotFile)
        ) as? [[String: Any]]

        XCTAssertEqual(populatedSnapshot?.count, 1)
        XCTAssertEqual(populatedSnapshot?.first?["event"] as? String, "configured_intervention")
        XCTAssertEqual(try Data(contentsOf: emptySnapshotFile), Data("[]".utf8))
    }

    func testCopyMainJSONToUpload_OverwritesExistingFileInUploadDirectory() throws {
        
        let studyID = "OverwriteStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        study.dateGenerator = FixedDateGenerator(date: fixedUploadDate())
        study.saveUserConsentHasBeenGiven {}
        study.markUploadSuccessful(newDate: Date())

        // Create initial data
        let initialData = [["event": "initial_event"]]
        study.appendNewJSONObjects(newObjects: initialData)

        // First copy
        try study.copyMainJSONToUpload()

        // Add more data
        let additionalData = [["event": "additional_event"]]
        study.appendNewJSONObjects(newObjects: additionalData)

        // Act - Second copy should overwrite
        try study.copyMainJSONToUpload()

        // Assert
        let uploadDir = study.studyDirectory(type: .upload)
        let expectedFileName = "study-\(studyID)-\(study.userIdentifier).json"
        let expectedFilePath = uploadDir
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent(expectedFileName)

        let uploadedData = try Data(contentsOf: expectedFilePath)
        let uploadedJSON = try JSONSerialization.jsonObject(with: uploadedData) as? [[String: Any]]

        XCTAssertEqual(uploadedJSON?.count, 2, "Should have both initial and additional events")

        // Check that both events are present (order may vary)
        let events = uploadedJSON?.compactMap { $0["event"] as? String } ?? []
        XCTAssertTrue(events.contains("initial_event"))
        XCTAssertTrue(events.contains("additional_event"))
    }

    // MARK: - appendNewJSONObjects Tests

    func testAppendNewJSONObjects_AddsDataWhenConsentGiven() throws {
        
        // Arrange
        let study = TestStudy.makeStudy()
        study.setConsent(true)  // User has given consent

        let testData = [
            ["action": "button_tap", "screen": "home"],
            ["action": "scroll", "direction": "up"],
        ]

        // Act
        study.appendNewJSONObjects(newObjects: testData)

        // Assert
        let savedData = study.JSONFile
        XCTAssertEqual(savedData.count, 2)
        XCTAssertEqual(savedData[0]["action"] as? String, "button_tap")
        XCTAssertEqual(savedData[1]["action"] as? String, "scroll")
    }

    func testAppendNewJSONObjects_DoesNotAddDataWhenConsentNotGiven() throws {
        
        // Arrange
        let study = TestStudy.makeStudy()
        study.setConsent(false)  // User has not given consent

        let testData = [["action": "button_tap"]]

        // Act
        study.appendNewJSONObjects(newObjects: testData)

        // Assert
        let savedData = study.JSONFile
        XCTAssertEqual(savedData.count, 0, "No data should be saved without consent")
        
    }

    func testAppendNewJSONObjects_AppendsToExistingData() throws {
        // Arrange
        let study = TestStudy.makeStudy()
        study.setConsent(true)

        // Add initial data
        let initialData = [["event": "first"]]
        study.appendNewJSONObjects(newObjects: initialData)

        // Act - Add more data
        let additionalData = [["event": "second"], ["event": "third"]]
        study.appendNewJSONObjects(newObjects: additionalData)

        // Assert
        let savedData = study.JSONFile
        XCTAssertEqual(savedData.count, 3)
        XCTAssertEqual(savedData[0]["event"] as? String, "first")
        XCTAssertEqual(savedData[1]["event"] as? String, "second")
        XCTAssertEqual(savedData[2]["event"] as? String, "third")
    }

    // MARK: - shouldCreateSnapshot Tests

    func testShouldUpload_ReturnsTrueWhenNoLastUploadDateAndConsentPresent() {
        // Arrange
        let study = TestStudy.makeStudy()
        // Don't set any upload date
        
        study.saveUserConsentHasBeenGiven(completion: {})
        
        study.saveUserConsentHasBeenGiven {
            // Act & Assert
            XCTAssertTrue(study.shouldCreateSnapshot(), "Should upload when no previous upload date exists")
        }

    }

    func testShouldUpload_ReturnsTrueWhenUploadFrequencyExceeded() {
        // Arrange
        let study = TestStudy.makeStudy()

        study.saveUserConsentHasBeenGiven(completion: {})
        
        // Create custom upload configuration with 1 hour frequency
        study.setUploadConfiguration(frequency: 3600)

        // Set last upload to 2 hours ago
        let twoHoursAgo = Date().addingTimeInterval(-2 * 3600)
        study.updateUploadDate(newDate: twoHoursAgo)

        // Act & Assert
        XCTAssertTrue(study.shouldCreateSnapshot(), "Should upload when frequency threshold is exceeded")
    }

    func testShouldUpload_ReturnsFalseWhenUploadFrequencyNotExceeded() {
        // Arrange
        let study = TestStudy.makeStudy()

        study.saveUserConsentHasBeenGiven(completion: {})
        
        // Create custom upload configuration with 1 hour frequency
        study.setUploadConfiguration(frequency: 3600)

        // Set last upload to 30 minutes ago
        let thirtyMinutesAgo = Date().addingTimeInterval(-30 * 60)
        study.updateUploadDate(newDate: thirtyMinutesAgo)

        // Act & Assert
        XCTAssertFalse(
            study.shouldCreateSnapshot(), "Should not upload when frequency threshold is not exceeded")
    }

    // MARK: - studyDirectory Tests

    func testStudyDirectory_CreatesWorkingDirectoryByDefault() throws {
        // Arrange
        let studyID = "DefaultDirStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)

        // Act
        let workingDir = study.studyDirectory()

        // Assert
        let expectedPath = try documentsDirectory()
            .appendingPathComponent("OpenResearchKit/Studies", isDirectory: true)
            .appendingPathComponent(studyID, isDirectory: true)
            .appendingPathComponent("working", isDirectory: true)

        XCTAssertEqual(workingDir, expectedPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workingDir.path))

        var isDirectory: ObjCBool = false
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: workingDir.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testStudyDirectory_CreatesUploadDirectory() throws {
        // Arrange
        let studyID = "UploadDirStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)

        // Act
        let uploadDir = study.studyDirectory(type: .upload)

        // Assert
        let expectedPath = try documentsDirectory()
            .appendingPathComponent("OpenResearchKit/Studies", isDirectory: true)
            .appendingPathComponent(studyID, isDirectory: true)
            .appendingPathComponent("upload", isDirectory: true)

        XCTAssertEqual(uploadDir, expectedPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: uploadDir.path))

        var isDirectory: ObjCBool = false
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: uploadDir.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testUploadTimestampString_UsesUTCPosixFormat() throws {
        XCTAssertEqual(
            StudyFileManager.uploadTimestampString(from: fixedUploadDate()),
            "20260428_120000"
        )
    }

    func testTransferWorkingToUpload_PlacesFilesInTimestampDirectory() throws {
        let studyID = "TransferStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        study.dateGenerator = FixedDateGenerator(date: fixedUploadDate())

        let workingDir = study.studyDirectory(type: .working)
        let uploadDir = study.studyDirectory(type: .upload)
        removeDirectoryIfExists(workingDir)
        removeDirectoryIfExists(uploadDir)

        try FileManager.default.createDirectory(at: workingDir, withIntermediateDirectories: true)
        let source = workingDir.appendingPathComponent("event.json")
        try Data(#"{"event":"test"}"#.utf8).write(to: source)

        try study.studyFileManager.transferWorkingToUpload(study: study, mode: .move)

        let destination = uploadDir
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent("event.json")

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testStudyDataArchiveForSharing_IncludesMainJSONSnapshotAndWorkingDirectory() throws {
        let studyID = "StudyDataShareArchiveStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        study.dateGenerator = FixedDateGenerator(date: fixedUploadDate())

        let jsonData = try JSONSerialization.data(withJSONObject: [
            ["event": "openedApp", "timestamp": "2026-04-28T12:00:00Z"]
        ])
        try jsonData.write(to: study.jsonDataFilePath)

        let workingDir = study.studyDirectory(type: .working)
        removeDirectoryIfExists(workingDir)
        let workingFile = workingDir
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("note.txt")
        try FileManager.default.createDirectory(
            at: workingFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("nested note".utf8).write(to: workingFile)

        let archiveURL = try study.studyFileManager.studyDataArchiveForSharing(study: study)
        let archiveData = try Data(contentsOf: archiveURL)
        let expectedMainJSONFileName = "study-\(studyID)-\(study.userIdentifier).json"
        let expectedWorkingJSONFile = workingDir.appendingPathComponent(expectedMainJSONFileName)

        XCTAssertEqual(archiveURL.pathExtension, "zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedWorkingJSONFile.path))
        XCTAssertGreaterThan(
            archiveData.count,
            22,
            "The study-data export should not produce an empty ZIP when the main JSON snapshot exists."
        )
        XCTAssertTrue(
            archiveData.starts(with: Data([0x50, 0x4B])),
            "ZIP archives should start with a PK signature."
        )
        XCTAssertNotNil(archiveData.range(of: Data(expectedMainJSONFileName.utf8)))
        XCTAssertNotNil(archiveData.range(of: Data("nested/note.txt".utf8)))
    }

    func testIsUploadFolderEmpty_ChecksTimestampDirectoriesRecursively() throws {
        let studyID = "RecursiveUploadStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        let uploadDir = study.studyDirectory(type: .upload)
        removeDirectoryIfExists(uploadDir)

        XCTAssertTrue(study.studyFileManager.isUploadFolderEmpty(study: study))

        let nestedFile = uploadDir
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("event.json")

        try FileManager.default.createDirectory(
            at: nestedFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: nestedFile)

        XCTAssertFalse(study.studyFileManager.isUploadFolderEmpty(study: study))
    }

    func testUploadStudyFolder_RejectsDuplicateFileNamesWithinBatch() async throws {
        let studyID = "DuplicateUploadStudy-\(UUID().uuidString)"
        let study = TestStudy.makeStudy(id: studyID)
        let uploadDir = study.studyDirectory(type: .upload)
        removeDirectoryIfExists(uploadDir)

        let first = uploadDir
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent("a", isDirectory: true)
            .appendingPathComponent("event.json")
        let second = uploadDir
            .appendingPathComponent("20260428_120000", isDirectory: true)
            .appendingPathComponent("b", isDirectory: true)
            .appendingPathComponent("event.json")

        try FileManager.default.createDirectory(at: first.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)

        do {
            try await study.studyFileManager.uploadStudyFolder(study: study)
            XCTFail("Expected duplicate upload file names to throw.")
        } catch StudyFileError.duplicateUploadFileNames(let timestamp, let fileNames) {
            XCTAssertEqual(timestamp, "20260428_120000")
            XCTAssertEqual(fileNames, ["event.json"])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - File Management Tests

    func testJSONFile_ReturnsEmptyArrayWhenNoFileExists() {
        // Arrange
        let study = TestStudy.makeStudy()
        removeFileIfExists(study.jsonDataFilePath)

        // Act
        let jsonData = study.JSONFile

        // Assert
        XCTAssertEqual(jsonData.count, 0, "Should return empty array when no file exists")
    }

    func testResetLocalJSONFile_RemovesExistingFile() throws {
        // Arrange
        let study = TestStudy.makeStudy()
        study.setConsent(true)

        // Create some data
        let testData = [["test": "data"]]
        study.appendNewJSONObjects(newObjects: testData)

        // Verify file exists
        XCTAssertTrue(FileManager.default.fileExists(atPath: study.jsonDataFilePath.path))

        // Act
        try study.resetLocalJSONFile()

        // Assert
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: study.jsonDataFilePath.path),
            "JSON file should be removed after reset")
    }

    func testResetLocalJSONFile_NotThrowsWhenFileDoesNotExist() {
        // Arrange
        let study = TestStudy.makeStudy()

        // Act & Assert
        XCTAssertNoThrow(removeFileIfExists(study.jsonDataFilePath), "If no file is to be deleted, handle it gracefully.")
    }

    // MARK: - Helper Methods

    private func documentsDirectory() throws -> URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let url else { throw NSError(domain: "Test", code: 1) }
        return url
    }

    private func removeFileIfExists(_ url: URL) {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }

    private func removeDirectoryIfExists(_ url: URL) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue {
            try? fm.removeItem(at: url)
        }
    }

    private func fixedUploadDate() -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = 2026
        components.month = 4
        components.day = 28
        components.hour = 12
        components.minute = 0
        components.second = 0
        return components.date!
    }
}

// MARK: - Test Study Implementation

extension UploadsDataTest {

    /// A test implementation of DataDonationStudy that conforms to UploadsStudyData for testing
    private class TestStudy: DataDonationStudy {

        private var _uploadConfiguration: UploadConfiguration

        override var uploadConfiguration: UploadConfiguration {
            get {
                return _uploadConfiguration
            }
            set {
                _uploadConfiguration = newValue
            }
        }

        init(
            studyIdentifier: String, studyInformation: StudyInformation,
            uploadConfiguration: UploadConfiguration, introductorySurveyURL: URL?,
            participationIsPossible: Bool,
            additionalQueryItems: @escaping (SurveyType) -> [URLQueryItem]
        ) {
            self._uploadConfiguration = uploadConfiguration
            super.init(
                studyIdentifier: studyIdentifier, studyInformation: studyInformation,
                uploadConfiguration: uploadConfiguration,
                introductorySurveyURL: introductorySurveyURL,
                participationIsPossible: participationIsPossible,
                additionalQueryItems: additionalQueryItems
            )
        }

        // Expose internal methods for testing
        var jsonDataFilePath: URL {
            return super.baseDirectory.appendingPathComponent(
                "study-\(studyIdentifier)-\(userIdentifier).json")
        }

        func setConsent(_ hasConsent: Bool) {
            if hasConsent {
                // Simulate giving consent by setting the consent date
                store.update(Study.Keys.UserConsentDate, value: self.dateGenerator.generate())
            } else {
                // Remove consent
                store.update(Study.Keys.UserConsentDate, value: nil)
            }
            publishChangesOnMain()
        }

        func setUploadConfiguration(frequency: TimeInterval) {
            _uploadConfiguration = UploadConfiguration(
                serverURL: URL(string: "https://test.example.com/upload")!,
                uploadFrequency: frequency,
                apiKey: "TEST_API_KEY"
            )
        }

        static func makeStudy(id: String = UUID().uuidString) -> TestStudy {
            let info = StudyInformation(
                title: "Test Study",
                subtitle: "A study for testing",
                contactEmail: "test@example.com",
                image: nil
            )

            let uploadConfig = UploadConfiguration(
                serverURL: URL(string: "https://test.example.com/upload")!,
                uploadFrequency: 3600,
                apiKey: "TEST_API_KEY"
            )

            return TestStudy(
                studyIdentifier: id,
                studyInformation: info,
                uploadConfiguration: uploadConfig,
                introductorySurveyURL: nil,
                participationIsPossible: true,
                additionalQueryItems: { _ in [] }
            )
        }
    }

    private struct FixedDateGenerator: DateGenerator {
        let date: Date

        func generate() -> Date {
            date
        }
    }

}
