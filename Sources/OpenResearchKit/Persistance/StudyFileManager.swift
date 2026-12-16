//
//  StudyFileManager.swift
//  OpenResearchKit
//
//  Created by Lennart Fischer on 13.09.25.
//

import Foundation
import OSLog
import ZIPFoundation

public enum FileTransferMode {
    
    /// Moves files in the `working` directory to the upload directory.
    case move
    
    /// Copy files in the `working` directory to the upload directory. Useful for situations where you want to alter the files later and only upload intermediate files.
    case copy
    
}

public enum StudyFileError: Error {
    case notInStudyDirectory
    case notRegularFile
    case wrongSourceDirectory // e.g. trying to transfer from upload -> upload
    case cannotDetermineRelativePath
    case cannotDetermineUploadTimestamp
    case duplicateUploadFileNames(timestamp: String, fileNames: [String])
    case flatUploadFileFound(URL)
    case invalidUploadBatchDirectory(URL)
    case cannotCreateZipArchive(URL, String)
}

public class StudyFileManager {

    public init(
        studiesProvider: @escaping @MainActor @Sendable () -> [Study] = {
            StudyRegistry.shared.studies
        },
        uploader: StudyDataUploader
    ) {
        self.studiesProvider = studiesProvider
        self.uploader = uploader
    }

    private let studiesProvider: @MainActor @Sendable () -> [Study]
    private let fileManager: FileManager = .default
    private let uploader: StudyDataUploader

    public static func uploadTimestampString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: date)
    }

    public func uploadBatchDirectory(study: Study, date: Date? = nil) throws -> URL {
        let timestamp = Self.uploadTimestampString(from: date ?? study.dateGenerator.generate())
        let directory = study.studyDirectory(type: .upload)
            .appendingPathComponent(timestamp, isDirectory: true)

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        return directory
    }

    /// Deletes all files present in the study directory (either the `upload` or the `working` directory).
    public func deleteAllFiles(study: any UploadsStudyData, type: StudyDataDirectoryType) throws {
        
        Logger.research.info("Removing all files in the directory '\(type.directoryName)' for study \(study.studyIdentifier).")
        
        let baseDirectory = study.studyDirectory(type: type)
        
        for file in try fileManager.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil) {
            
            try fileManager.removeItem(at: file)
            
        }
        
        Logger.research.info("Successfully removed all files in the directory '\(type.directoryName)' for study \(study.studyIdentifier).")
        
    }
    
    /// Transfers all regular files from the working directory to the upload directory.
    /// - Parameters:
    ///   - study: The study whose directories to use.
    ///   - mode: Whether to `.move` or `.copy` files. Default: `.move`.
    ///   - overwrite: If `true`, existing files at the destination will be replaced. Default: `true`.
    ///   - includeHiddenFiles: If `false`, dotfiles are skipped. Default: `false`.
    public func transferWorkingToUpload(
        study: Study,
        mode: FileTransferMode = .move,
        overwrite: Bool = true,
        includeHiddenFiles: Bool = false
    ) throws {

        let workingDir = study.studyDirectory(type: .working)
        let uploadDir = try uploadBatchDirectory(study: study)

        Logger.research.info("Transferring files (\(mode == .move ? "move" : "copy")) from working → upload batch \(uploadDir.lastPathComponent, privacy: .public) for study \(study.studyIdentifier, privacy: .public).")

        let items = try fileManager.contentsOfDirectory(at: workingDir, includingPropertiesForKeys: [.isRegularFileKey], options: [])

        for source in items {
            // Skip non-regular files and (optionally) hidden files
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            guard values.isRegularFile == true else { continue }
            if !includeHiddenFiles, values.isHidden == true { continue }
            
            let destination = uploadDir.appendingPathComponent(source.lastPathComponent)
            
            do {
                if overwrite, fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                
                switch mode {
                    case .move:
                        try fileManager.moveItem(at: source, to: destination)
                    case .copy:
                        try fileManager.copyItem(at: source, to: destination)
                }
                
            } catch {
                Logger.research.error("Failed to \(mode == .move ? "move" : "copy") \(source.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        
        Logger.research.info("Transfer complete: succeeded for study \(study.studyIdentifier).")
        
    }
    
    // MARK: - Single-file operations (with strict preconditions)
    
    /// Transfers a **single file** from the study's *working* directory into its *upload* directory.
    /// Preserves subdirectory structure relative to working directory if present.
    public func transferFileToUpload(
        study: Study,
        source: URL,
        mode: FileTransferMode = .move,
        overwrite: Bool = true
    ) throws {
        let workingDir = study.studyDirectory(type: .working)
        let uploadDir  = try uploadBatchDirectory(study: study)

        // Resolve symlinks/standardization to harden the containment check
        let src = source.resolvingSymlinksInPath().standardizedFileURL
        
        // Precondition 1: must live inside the study's working directory
        guard isDescendant(src, of: workingDir) else {
            throw StudyFileError.wrongSourceDirectory
        }
        // Precondition 2: must be a regular file
        guard try isRegularFile(src) else {
            throw StudyFileError.notRegularFile
        }
        // Compute relative path to preserve subfolders (if any)
        guard let relPath = relativePath(of: src, from: workingDir) else {
            throw StudyFileError.cannotDetermineRelativePath
        }
        let dest = uploadDir.appendingPathComponent(relPath)
        
        // Ensure destination directory exists
        try fileManager.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        
        if overwrite, fileManager.fileExists(atPath: dest.path) {
            try fileManager.removeItem(at: dest)
        }
        switch mode {
            case .move: try fileManager.moveItem(at: src, to: dest)
            case .copy: try fileManager.copyItem(at: src, to: dest)
        }
        Logger.research.info("\(mode == .move ? "Moved" : "Copied") file '\(src.lastPathComponent, privacy: .public)' to upload for study \(study.studyIdentifier).")
    }
    
    /// Deletes a **single file** from either the study's working or upload directory.
    public func deleteFile(study: Study, url: URL) throws {
        
        let workingDir = study.studyDirectory(type: .working)
        let uploadDir = study.studyDirectory(type: .upload)
        
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        
        // Precondition 1: must live inside working or upload dir
        guard isDescendant(target, of: workingDir) || isDescendant(target, of: uploadDir) else {
            throw StudyFileError.notInStudyDirectory
        }
        
        // Precondition 2: must be a regular file (avoid removing directories)
        guard try isRegularFile(target) else {
            throw StudyFileError.notRegularFile
        }
        
        try fileManager.removeItem(at: target)
        
        Logger.research.info("Deleted file '\(target.lastPathComponent, privacy: .public)' for study \(study.studyIdentifier).")
        
    }
    
    // MARK: - Uploading -

    public func upload(study: Study, file: URL) async throws {
        let timestamp = try uploadTimestamp(for: file, study: study)
        let existedBeforeWaiting = fileManager.fileExists(atPath: file.path)

        try await UploadCoordinator.shared.run(key: uploadQueueKey(for: study)) {
            if existedBeforeWaiting, !fileManager.fileExists(atPath: file.path) {
                return
            }
            await study.willUploadStudyFiles([file])
            try await upload(study: study, file: file, timestamp: timestamp)
        }
    }

    private func upload(study: Study, file: URL, timestamp: String) async throws {
        // Upload the study data to the configured study backend.
        try await uploader.uploadFile(
            filePath: file,
            studyIdentifier: study.studyIdentifier,
            userIdentifier: study.userIdentifier,
            publicUserIdentifier: study.publicUserIdentifier,
            timestamp: timestamp,
            fileName: file.lastPathComponent
        )

        // Delete the file after successful upload. Another process may have uploaded and deleted it meanwhile.
        guard fileManager.fileExists(atPath: file.path) else {
            return
        }
        try self.deleteFile(study: study, url: file)
    }

    // MARK: - Upload Remaining Files -

    /// Uploads all pending batch directories of the study, newest batch first.
    ///
    /// Sweeps all pending batches before throwing if any file could not be uploaded.
    /// - Parameter deleteEmptyDirectories: Whether emptied batch directories are removed.
    ///   Defaults to the study's `removesEmptyUploadDirectories`.
    public func uploadStudyFolder(study: Study, deleteEmptyDirectories: Bool? = nil) async throws {
        try await uploadPass(
            study: study,
            deleteEmptyDirectories: deleteEmptyDirectories ?? study.removesEmptyUploadDirectories,
            isAutomatic: false
        )
    }

    /// Uploads all pending batch directories of the study, newest batch first, for automatic retries.
    ///
    /// Unlike `uploadStudyFolder(study:)`, calls made while another automatic pass of the same study waits
    /// to start are combined into that pass, which picks up every batch staged before it starts. Files the
    /// server permanently rejected earlier in this process are skipped.
    /// - Returns: `false` if the call was combined into an automatic pass that was already waiting.
    @discardableResult
    public func uploadPendingStudyFolder(study: Study, deleteEmptyDirectories: Bool? = nil) async throws -> Bool {
        try await uploadPass(
            study: study,
            deleteEmptyDirectories: deleteEmptyDirectories ?? study.removesEmptyUploadDirectories,
            isAutomatic: true
        )
    }

    /// Uploads a batch directory to the configured backend.
    ///
    /// - Parameters:
    ///   - study: `Study` to be uploaded
    ///   - batchDirectory: The URL of the directory
    ///   - deleteEmptyDirectories: Specify whether the file should be deleted after upload.
    /// - Returns: `true` if a file was uploaded successfully.
    @discardableResult
    public func uploadBatch(study: Study, batchDirectory: URL, deleteEmptyDirectories: Bool = true) async throws -> Bool {
        try await UploadCoordinator.shared.run(key: uploadQueueKey(for: study)) {
            guard fileManager.fileExists(atPath: batchDirectory.path) else {
                return false
            }
            return try await uploadBatchFiles(study: study, batchDirectory: batchDirectory, skipsRejectedFiles: false).didUpload
        }
    }

    private func uploadQueueKey(for study: Study) -> String {
        study.studyDirectory(type: .upload).resolvingSymlinksInPath().standardizedFileURL.path
    }

    @discardableResult
    private func uploadPass(
        study: Study,
        deleteEmptyDirectories: Bool,
        isAutomatic: Bool
    ) async throws -> Bool {
        let key = uploadQueueKey(for: study)
        let operation = { [self] () async throws -> (didUpload: Bool, didEmpty: Bool, error: Error?) in
            let (batchDirectories, layoutErrors) = try uploadBatchDirectories(in: study.studyDirectory(type: .upload))
            for error in layoutErrors {
                Logger.research.error("Skipped invalid upload item of study '\(study.studyIdentifier)': \(String(describing: error)).")
            }
            guard !batchDirectories.isEmpty else {
                return (false, false, layoutErrors.first)
            }

            var didUpload = false
            var primaryError: Error? = layoutErrors.first

            // A batch that cannot be uploaded never keeps the other batches from being uploaded.
            for batchDirectory in batchDirectories {
                do {
                    let result = try await uploadBatchFiles(
                        study: study,
                        batchDirectory: batchDirectory,
                        skipsRejectedFiles: isAutomatic
                    )
                    didUpload = didUpload || result.didUpload
                    primaryError = preferredError(current: primaryError, candidate: result.error)
                } catch {
                    Logger.research.error("Skipped upload batch '\(batchDirectory.lastPathComponent, privacy: .public)' of study '\(study.studyIdentifier)': \(String(describing: error)).")
                    primaryError = preferredError(current: primaryError, candidate: error)
                }

                if deleteEmptyDirectories {
                    removeEmptyDirectories(under: batchDirectory)
                }
            }

            if didUpload {
                study.markUploadSuccessful()
            }

            return (didUpload, isUploadFolderEmpty(study: study), primaryError)
        }

        let outcome: (didUpload: Bool, didEmpty: Bool, error: Error?)
        if isAutomatic {
            guard let coalescedOutcome = try await UploadCoordinator.shared.runCoalesced(key: key, operation) else {
                return false
            }
            outcome = coalescedOutcome
        } else {
            outcome = try await UploadCoordinator.shared.run(key: key, operation)
        }

        if outcome.didUpload {
            try await study.didUploadStudyFolder()
        }

        if outcome.didEmpty && isUploadFolderEmpty(study: study) {
            try await study.didFinishAllPendingUploads()
        }

        if let error = outcome.error {
            throw error
        }

        return true
    }

    private func uploadBatchFiles(
        study: Study,
        batchDirectory: URL,
        skipsRejectedFiles: Bool
    ) async throws -> (didUpload: Bool, error: Error?) {
        let timestamp = batchDirectory.lastPathComponent
        var files = try uploadableFiles(in: batchDirectory)
        var didUpload = false
        var primaryError: Error?

        try validateUniqueUploadFileNames(files: files, timestamp: timestamp)

        if skipsRejectedFiles {
            var retryableFiles: [URL] = []
            for file in files {
                if await !UploadCoordinator.shared.isPermanentlyRejected(rejectionKey(for: file)) {
                    retryableFiles.append(file)
                }
            }
            files = retryableFiles
        }

        if !files.isEmpty {
            await study.willUploadStudyFiles(files)
        }

        for source in files {
            // Another process may have uploaded and deleted the file since it was listed.
            guard fileManager.fileExists(atPath: source.path) else {
                continue
            }

            do {
                Logger.research.info("Uploading file '\(source.absoluteString)' of study '\(study.studyIdentifier)' from batch '\(timestamp, privacy: .public)'...")

                try await upload(study: study, file: source, timestamp: timestamp)
                await UploadCoordinator.shared.setPermanentlyRejected(false, key: rejectionKey(for: source))
                didUpload = true
            } catch {
                Logger.research.error("Uploading file '\(source.absoluteString)' of study '\(study.studyIdentifier)' from batch '\(timestamp, privacy: .public)' failed: \(String(describing: error)).")
                if (error as? UploadError)?.isPermanentServerRejection == true {
                    await UploadCoordinator.shared.setPermanentlyRejected(true, key: rejectionKey(for: source))
                }
                primaryError = preferredError(current: primaryError, candidate: error)
            }
        }

        return (didUpload, primaryError)
    }

    private func rejectionKey(for file: URL) -> String {
        file.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func preferredError(current: Error?, candidate: Error?) -> Error? {
        guard let candidate else { return current }
        guard let current else { return candidate }
        let currentIsPermanent = (current as? UploadError)?.isPermanentServerRejection == true
        let candidateIsPermanent = (candidate as? UploadError)?.isPermanentServerRejection == true
        return (currentIsPermanent && !candidateIsPermanent) ? candidate : current
    }
    
    /// Using this assumes that all data residing in the upload directory was already consented for sharing.
    public func uploadAllRemainingFiles() async throws {
        
        for study in await studiesProvider() {
            
            // Upload each study folder individually and catch errors here to not block other study uploads.
            do {
                try await self.uploadStudyFolder(study: study)
            } catch {
                Logger.research.error("Failed to upload remaining files of the study \(study.studyIdentifier): \(String(describing: study))")
            }
            
        }
        
    }
    
    public func isUploadFolderEmpty(study: Study) -> Bool {
        
        let uploadDir = study.studyDirectory(type: .upload)
        
        do {

            return try uploadableFiles(in: uploadDir).isEmpty

        } catch {
            
            Logger.research.error("Failed to check upload folder for study \(study.studyIdentifier): \(String(describing: error), privacy: .public)")
            
            return false
            
        }
    }

    public func studyDataArchiveForSharing(study: Study, date: Date? = nil) throws -> URL {
        let timestamp = Self.uploadTimestampString(from: date ?? study.dateGenerator.generate())
        let exportDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("OpenResearchKitExports", isDirectory: true)
            .appendingPathComponent(study.studyIdentifier, isDirectory: true)
        let workingDirectory = study.studyDirectory(type: .working)
        let destination = try sharingArchiveDestination(
            exportDirectory: exportDirectory,
            fileName: "\(study.studyIdentifier)-\(study.userIdentifier)-study-data-\(timestamp).zip"
        )

        try study.copyMainJSONToWorkingDirectory()
        try zipDirectoryContents(sourceDirectory: workingDirectory, destination: destination)

        return destination
    }
    
    // MARK: - Helpers -
    
    /// True if `child` URL is inside `parent` directory (after resolving symlinks/standardizing).
    private func isDescendant(_ child: URL, of parent: URL) -> Bool {
        let childPath  = child.resolvingSymlinksInPath().standardizedFileURL.path
        let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
        return childPath.hasPrefix(parentPath.hasSuffix("/") ? parentPath : parentPath + "/")
    }

    private func sharingArchiveDestination(exportDirectory: URL, fileName: String) throws -> URL {
        try fileManager.createDirectory(at: exportDirectory, withIntermediateDirectories: true)

        let destination = exportDirectory.appendingPathComponent(fileName)

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }

        return destination
    }

    private func zipDirectoryContents(sourceDirectory: URL, destination: URL) throws {
        do {
            try fileManager.zipItem(
                at: sourceDirectory,
                to: destination,
                shouldKeepParent: false,
                compressionMethod: .deflate
            )
        } catch {
            throw StudyFileError.cannotCreateZipArchive(sourceDirectory, error.localizedDescription)
        }
    }

    /// Returns the path of `child` relative to `parent` (both resolved). Returns nil if not contained.
    private func relativePath(of child: URL, from parent: URL) -> String? {
        let childURL  = child.resolvingSymlinksInPath().standardizedFileURL
        let parentURL = parent.resolvingSymlinksInPath().standardizedFileURL
        guard isDescendant(childURL, of: parentURL) else { return nil }
        let childPath  = childURL.path
        let parentPath = parentURL.path
        let base = parentPath.hasSuffix("/") ? parentPath : parentPath + "/"
        return String(childPath.dropFirst(base.count))
    }
    
    /// Checks that URL points to a regular file (not dir, not package).
    private func isRegularFile(_ url: URL) throws -> Bool {
        let vals = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
        return vals.isRegularFile == true && vals.isDirectory != true
    }

    private func isDirectory(_ url: URL) throws -> Bool {
        let vals = try url.resourceValues(forKeys: [.isDirectoryKey])
        return vals.isDirectory == true
    }

    private func uploadTimestamp(for file: URL, study: Study) throws -> String {
        let uploadDirectory = study.studyDirectory(type: .upload)

        guard let relativePath = relativePath(of: file, from: uploadDirectory) else {
            throw StudyFileError.notInStudyDirectory
        }

        guard let timestamp = relativePath.split(separator: "/").first.map(String.init) else {
            throw StudyFileError.cannotDetermineUploadTimestamp
        }

        guard isCanonicalUploadTimestamp(timestamp) else {
            throw StudyFileError.invalidUploadBatchDirectory(file.deletingLastPathComponent())
        }

        return timestamp
    }

    /// Lists the batch directories newest first, together with errors for items that are not valid batches.
    ///
    /// Invalid items are reported instead of thrown so they never keep the valid batches from being uploaded.
    private func uploadBatchDirectories(in uploadDirectory: URL) throws -> (directories: [URL], errors: [Error]) {
        let items = try fileManager.contentsOfDirectory(
            at: uploadDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey],
            options: []
        )

        var directories: [URL] = []
        var errors: [Error] = []

        for item in items {
            // The item may have been removed by a concurrent pass since the directory was listed.
            guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey]) else {
                continue
            }

            if values.isHidden == true {
                continue
            }

            if values.isRegularFile == true {
                errors.append(StudyFileError.flatUploadFileFound(item))
                continue
            }

            guard values.isDirectory == true else {
                continue
            }

            guard isCanonicalUploadTimestamp(item.lastPathComponent) else {
                errors.append(StudyFileError.invalidUploadBatchDirectory(item))
                continue
            }

            directories.append(item)
        }

        return (directories.sorted { $0.lastPathComponent > $1.lastPathComponent }, errors)
    }

    private func uploadableFiles(in directory: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else {
            return []
        }

        if try isRegularFile(directory) {
            return [directory]
        }

        guard try isDirectory(directory) else {
            return []
        }

        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [URL] = []

        for case let url as URL in enumerator {
            if try isRegularFile(url) {
                files.append(url)
            }
        }

        return files.sorted { $0.path < $1.path }
    }

    private func validateUniqueUploadFileNames(files: [URL], timestamp: String) throws {
        let grouped = Dictionary(grouping: files, by: \.lastPathComponent)
        let duplicates = grouped
            .filter { $0.value.count > 1 }
            .map(\.key)
            .sorted()

        if !duplicates.isEmpty {
            throw StudyFileError.duplicateUploadFileNames(timestamp: timestamp, fileNames: duplicates)
        }
    }

    private func isCanonicalUploadTimestamp(_ timestamp: String) -> Bool {
        let pattern = #"^\d{8}_\d{6}$"#
        return timestamp.range(of: pattern, options: .regularExpression) != nil
    }

    /// Removes empty directories under and including `directory`.
    ///
    /// Uses `rmdir`, which never removes a directory that is not empty, so a snapshot written into a batch
    /// directory while it is being cleaned up is never deleted.
    private func removeEmptyDirectories(under directory: URL) {
        guard fileManager.fileExists(atPath: directory.path) else {
            return
        }

        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let directories = enumerator
            .compactMap { $0 as? URL }
            .filter { (try? isDirectory($0)) == true }
            .sorted { $0.path.count > $1.path.count }

        for childDirectory in directories {
            removeDirectoryIfEmpty(childDirectory)
        }

        removeDirectoryIfEmpty(directory)
    }

    private func removeDirectoryIfEmpty(_ directory: URL) {
        let result = directory.withUnsafeFileSystemRepresentation { path in
            path.map { rmdir($0) } ?? -1
        }
        guard result != 0 else {
            return
        }
        let error = errno
        // Not empty or already gone: both are expected while snapshots are written concurrently.
        if error != ENOTEMPTY && error != EEXIST && error != ENOENT {
            Logger.research.error("Failed to remove empty upload directory '\(directory.lastPathComponent, privacy: .public)': \(String(cString: strerror(error)), privacy: .public)")
        }
    }

}

/// Serializes upload passes per study upload directory so concurrent callers never upload the same file twice.
private actor UploadCoordinator {

    static let shared = UploadCoordinator()

    private var tails: [String: Task<Void, Never>] = [:]
    private var waitingCoalescedPasses: Set<String> = []
    private var permanentlyRejectedFiles: Set<String> = []

    /// Runs the operation after every operation queued earlier for the key.
    func run<T>(key: String, _ operation: () async throws -> T) async rethrows -> T {
        try await enqueue(key: key, onStart: {}, operation)
    }

    /// Like `run`, but returns `nil` without running the operation when another coalesced operation
    /// for the key is queued and has not started yet. At most one such operation waits behind a running one.
    func runCoalesced<T>(key: String, _ operation: () async throws -> T) async rethrows -> T? {
        guard waitingCoalescedPasses.insert(key).inserted else {
            return nil
        }
        return try await enqueue(key: key, onStart: { self.waitingCoalescedPasses.remove(key) }, operation)
    }

    func isPermanentlyRejected(_ key: String) -> Bool {
        permanentlyRejectedFiles.contains(key)
    }

    func setPermanentlyRejected(_ isRejected: Bool, key: String) {
        if isRejected {
            permanentlyRejectedFiles.insert(key)
        } else {
            permanentlyRejectedFiles.remove(key)
        }
    }

    private func enqueue<T>(
        key: String,
        onStart: () -> Void,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        let previous = tails[key]
        var finish: AsyncStream<Void>.Continuation!
        let stream = AsyncStream<Void> { finish = $0 }
        tails[key] = Task {
            await previous?.value
            for await _ in stream {}
        }
        defer { finish.finish() }
        await previous?.value
        onStart()
        return try await operation()
    }

}
