//
//  Study.swift
//
//
//  Created by Frederik Riedel on 18.11.22.
//

import Foundation
import UIKit
import SwiftUI
import OSLog

open class Study: ObservableObject, GeneralStudy, HasIntroductorySurvey, HasNotifications, UploadsStudyData {
    
    public let studyIdentifier: String
    public let studyInformation: StudyInformation
    public var uploadConfiguration: UploadConfiguration
    public let introductorySurveyURL: URL?
    public var participationIsPossible: Bool
    public let sharedAppGroupIdentifier: String?
    public var additionalQueryItems: (SurveyType) -> [URLQueryItem] = { _ in [] }
    
    private let clientFactory: (UploadConfiguration) -> any APIProtocol

    lazy var client: any APIProtocol = clientFactory(uploadConfiguration)
    
    public lazy var uploader: StudyDataUploader = {
        StudyDataUploader(client: client)
    }()
    
    public lazy var studyFileManager: StudyFileManager = {
        StudyFileManager(uploader: uploader)
    }()
    
    /// Creates a study without creating its upload client.
    /// - Parameter clientFactory: Called on first client access with the current upload configuration.
    public init(
        studyIdentifier: String,
        studyInformation: StudyInformation,
        uploadConfiguration: UploadConfiguration,
        introductorySurveyURL: URL?,
        participationIsPossible: Bool = true,
        sharedAppGroupIdentifier: String? = nil,
        clientFactory: @escaping (UploadConfiguration) -> any APIProtocol = {
            Client(baseURL: $0.serverURL, apiKey: $0.apiKey)
        },
        additionalQueryItems: @escaping (SurveyType) -> [URLQueryItem] = { _ in [] }
    ) {
        self.studyIdentifier = studyIdentifier
        self.studyInformation = studyInformation
        self.uploadConfiguration = uploadConfiguration
        self.clientFactory = clientFactory
        
        
        self.introductorySurveyURL = introductorySurveyURL
        self.participationIsPossible = participationIsPossible
        self.sharedAppGroupIdentifier = sharedAppGroupIdentifier
        self.additionalQueryItems = additionalQueryItems
    }
    
    open func currentDisplayStatus() async throws -> StudyStatus {
        
        if isCompleted {
            return .successStyle(text: "Completed")
        }
        
        if terminationBeforeCompletionDate != nil {
            return .errorStyle(text: "Terminated")
        }
        
        if meetsRecommendationCriteria && !hasUserGivenConsent {
            return .mutedStyle(text: "Available")
        }
        
        return .mutedStyle(text: "Unknown")
        
    }
    
    func surveyUrl(
        for surveyType: SurveyType,
        midStudySurveyIdentifier: String? = nil
    ) -> URL? {
        
        let additionalQueryItems: [URLQueryItem] = self.additionalQueryItems(surveyType)
        
        switch surveyType {
                
        case .introductory:
                
            return self.introductorySurveyURL?
                    .appendingQueryItem(name: "uuid", value: self.userIdentifier)
                    .appendingQueryItems(additionalQueryItems)
                
        case .completion:
                
            if let study = self as? LongTermStudy {
                
                let url = study.concludingSurveyURL?.appendingQueryItem(name: "uuid", value: self.userIdentifier)
                
                if let study = self as? (any HasTreatmentGroups), let assignedGroup = study.selectedTreatmentGroup {
                    return url?.appendingQueryItem(name: Keys.AssignedGroup, value: assignedGroup.rawValue)
                }
                
                return url?.appendingQueryItems(additionalQueryItems)
                
            } else {
                return nil
            }
                
        case .mid:
            
            if let study = self as? (any HasMidSurvey),
               let midStudySurvey = study.midStudySurvey(identifier: midStudySurveyIdentifier) {
                return midStudySurvey.url
                    .appendingQueryItem(name: "uuid", value: self.userIdentifier)
                    .appendingQueryItems(additionalQueryItems)
            } else {
                return nil
            }
                
        }
    }
    
    open var hasExpired: Bool {
        return false
    }
    
    open var isActive: Bool {
        
        let consentedNotDismissed = self.hasUserGivenConsent // && !self.isDismissedByUser
        
        return consentedNotDismissed
        
    }
    
    // MARK: - Eligibility -
    
    /// The eligibility status of a study is checked before a study is started.
    /// It prevent users from participating in the study if they are not eligible
    /// If a non-eligible user tries to start participating in a `Study` manually (e.g. via a Deep Link), an alert will be shown indicating that the user
    /// does not match the conditions set for participating in the study. This should enfore scientific soundness.
    open func isEligible() -> Bool {
        return participationIsPossible
    }
    
    /// Determines whether the `Study` should be recommended as part of the default study enrollment procedure
    /// in the host app. If set to `true`, the `Study` can only be started via a manual start (e.g. using an activation url).
    /// A `Study` will only get recommended if and only if the user is eligible via `isEligible` and the `Study` is not removed from recommendations
    /// via `removeFromRecommendations`.
    open func removeFromRecommendations() -> Bool {
        return false
    }
    
    /// A `Study` will only get recommended if and only if the user is eligible via `isEligible` and the `Study` is
    /// not removed from recommendations via `removeFromRecommendations`.
    var meetsRecommendationCriteria: Bool {
        return isEligible() && !removeFromRecommendations() && !hasExpired
    }
    
    // MARK: - Persistence -
    
    public lazy var store: StudyKeyValueStore = {
        StudyKeyValueStore(
            studyIdentifier: self.studyIdentifier,
            appGroup: self.sharedAppGroupIdentifier,
            valuesDidChange: { [weak self] in
                self?.didChangePersistedValues()
            }
        )
    }()

    /// The code that unlocks this study's advanced settings, or `nil` to hide the lock button.
    ///
    /// Without a code, advanced settings are available in Debug and TestFlight builds only.
    open var advancedSettingsUnlockCode: String? {
        return nil
    }

    /// Whether advanced settings are locked before they are first locked or unlocked.
    ///
    /// Defaults to unlocked in Debug and TestFlight builds, and locked otherwise.
    open var isAdvancedSettingsLockedByDefault: Bool {
        return !(Bundle.main.isInDebugMode || Bundle.main.isOnTestFlight)
    }

    /// Called after this study's persisted values change and the store lock is released.
    open func didChangePersistedValues() {}
    
    // MARK: - Actions -
    
    public func saveUserConsentHasBeenGiven(
        consentTimestamp: Date? = nil,
        completion: @escaping () -> Void
    ) {
        
        let timestamp = consentTimestamp ?? dateGenerator.generate()
        
        store.update(Keys.UserConsentDate, value: timestamp)
        
        publishChangesOnMain {
            self.prepareLocalNotifications {
                completion()
            }
        }
        
    }
    
    public func manuallyGiveUserConsent(
        timeStamp: Date? = nil,
        userId: String?,
        completion: @escaping () -> Void
    ) {

        let consentTimestamp = timeStamp ?? dateGenerator.generate()

        self.saveUserConsentHasBeenGiven(consentTimestamp: consentTimestamp, completion: {
            if let userId {
                self.userIdentifier = userId
            }
            completion()
        })

    }
    
    public func setPublicIdentifier(_ publicUserIdentifier: String) {
        
        // todo: make sure a those identifiers can only be set once manually to prevent overwriting
//        if self.publicUserIdentifier == nil {
            self.publicUserIdentifier = publicUserIdentifier
//        } else {
//            throw EnrollmentError.cannotOverrideExistingPublicIdentifier
//        }
        
    }
    
    /// Resets the research files in both working and upload directory and the main study file and all user identifiers locally.
    ///
    /// Attention: when overriding call `super.reset()` last to make sure that user identifiers that are potentially
    /// used for additional storage still exist.
    open func reset() throws {
        
        // Delete all files (order is important because the files rely on identifiers saved in the `store`)
        try resetLocalJSONFile()
        try studyFileManager.deleteAllFiles(study: self, type: .working)
        try studyFileManager.deleteAllFiles(study: self, type: .upload)
        
        // Reset state variables (e.g. study identifier, all dates, etc.)
        store.deleteAllValues()
    }
    
    open func handleIntroductionSurveyResults(consented: Bool, parameters: [String: String], dismissView: @escaping () -> Void) {
        
        if consented {
            
            if let study = self as? (any HasTreatmentGroups) {
                if let group = parameters["assignedGroup"] {
                    study.setRawAssignedGroup(group)
                } else if let group = parameters["groupid"] {
                    study.setRawAssignedGroup(group)
                }
            }
            
            self.saveUserConsentHasBeenGiven() {
                
                self.didFinishSurveyIntroPreCompletionHandler()
                
                dismissView()
                
                self.didCompleteIntroSurveyHandler(parameters: parameters)
                
                self.didFinishSurveyPostCompletionHandler()
                
                NotificationCenter.default.post(name: .userConsented, object: self)
                
            }
            
        } else {
            self.isDismissedByUser = true
            dismissView()
        }
        
    }
    
    open func setCompleted() {
        self.isCompleted = true
    }

    /// Records the result of the conclusion survey.
    ///
    /// A failed survey leaves both the survey and the study pending. A successful survey completes
    /// the study, unless the study requires a separate completion acknowledgement.
    func handleConclusionSurveyResult(success: Bool) {
        guard success else {
            return
        }

        if let study = self as? (any HasTerminationSurvey) {
            study.completeTerminationSurvey()
        }

        if let study = self as? LongTermStudy, study.requiresCompletionAcknowledgement {
            return
        }

        setCompleted()
    }
    
    // MARK: - Callbacks -
    
    open func didTerminateParticipation(terminationDate: Date) {
        self.appendNewJSONObjectsIfConsented(newObjects: [
            [
                "terminationReason": "terminatedByUser",
                "timestamp": terminationDate.timeIntervalSince1970
            ]
        ])
        self.uploadIfNecessary()
    }
    
    open func didFinishSurveyIntroPreCompletionHandler() {
        
    }
    
    open func didCompleteIntroSurveyHandler(parameters: [String: String]) {
        
    }
    
    open func didFinishSurveyPostCompletionHandler() {
        
    }
    
    open func didUploadStudyFolder() async throws {
        
    }

    /// Called with the files that will be uploaded before the first upload starts.
    @MainActor
    open func willUploadStudyFiles(_ files: [URL]) {

    }

    /// Called after an upload attempt when no non-hidden regular files remain in the upload directory.
    /// Empty directories and hidden files do not prevent this callback.
    open func didFinishAllPendingUploads() async throws {

    }
    
    // MARK: - Helpers -
    
    public internal(set) var dateGenerator: any DateGenerator = DefaultDateGenerator()
    
    // MARK: - HasIntroductionSurvey -
    
    open var invitationBannerView: AnyView {
        
        StudyBannerInvitation(study: self, surveyType: .introductory)
            .toAnyView()
        
    }
    
    open var shouldDisplayIntroductorySurvey: Bool {
        
        if introductorySurveyURL == nil {
            return false
        }
        
        return !completedIntroductionSurvey && !isDismissedByUser
        
    }

    // MARK: - Setup -
    
    /// Prepares and sets up local notifications for the study after user consent.
    ///
    /// This method is automatically called when a user gives consent to participate in a study.
    /// It handles the complete notification setup flow including:
    /// 1. Checking if the study requires notifications via `shouldHaveNotifications()`
    /// 2. Presenting a user-friendly alert explaining why notifications are needed
    /// 3. Requesting push notification permissions from the system
    /// 4. Calling `registerNotifications()` to set up study-specific notifications
    ///
    /// ## Notification Flow
    ///
    /// The method follows this sequence:
    /// - If `shouldHaveNotifications()` returns `false`, the completion handler is called immediately
    /// - If notifications are required, displays an alert to inform the user about post-study questionnaires
    /// - Upon user confirmation, requests system notification permissions
    /// - Calls `registerNotifications()` regardless of permission grant status
    /// - Executes the completion handler when the flow is complete
    ///
    /// ## Alert Content
    ///
    /// The alert displays localized content:
    /// - **Title**: "Post-Study-Questionnaire" (localized)
    /// - **Message**: "We'll send you a push notification when the study is concluded to fill out the post-questionnaire." (localized)
    /// - **Action**: "Ok" button to proceed with permission request
    ///
    /// ## Unit Testing Considerations
    ///
    /// When running unit tests (`Bundle.main.isRunningUnitTests` is `true`), the completion
    /// handler is called immediately to prevent UI interactions during automated testing.
    ///
    /// ## Usage Example
    ///
    /// ```swift
    /// // Called automatically during consent process
    /// study.saveUserConsentHasBeenGiven(consentTimestamp: Date()) {
    ///     // Notifications are now prepared
    ///     print("User consent saved and notifications prepared")
    /// }
    /// ```
    ///
    /// ## Implementation Notes
    ///
    /// - Permission denial doesn't prevent `registerNotifications()` from being called
    /// - The alert is presented on the topmost view controller in the hierarchy
    /// - All UI operations are performed on the main thread
    ///
    /// - Parameter completion: A closure executed when the notification preparation is complete.
    ///   Called immediately if notifications are disabled, or after the permission flow when enabled.
    ///   Defaults to an empty closure if not provided.
    ///
    /// - Important: This method should not be called directly. It's automatically invoked
    ///   as part of the user consent process in `saveUserConsentHasBeenGiven(consentTimestamp:completion:)`.
    ///
    /// - Note: The actual notification scheduling should be implemented in the `registerNotifications()`
    ///   method of conforming types.
    ///
    /// - SeeAlso:
    ///   - `shouldHaveNotifications()` for controlling whether notifications are used
    ///   - `registerNotifications()` for implementing study-specific notification scheduling
    ///   - `LocalPushController.shared.askUserForPushPermission(completion:)` for the permission request implementation
    internal func prepareLocalNotifications(completion: @escaping () -> Void = {}) {
        
        if shouldHaveNotifications() {
            
            let alert = UIAlertController(
                title: NSLocalizedString(
                    "Post-Study-Questionnaire", bundle: Bundle.module, comment: ""),
                message: NSLocalizedString(
                    "We’ll send you a push notification when the study is concluded to fill out the post-questionnaire.",
                    bundle: Bundle.module, comment: ""),
                preferredStyle: .alert
            )
            
            let proceedAction = UIAlertAction(title: "Ok", style: .default) { _ in
                LocalPushController.shared.askUserForPushPermission { success in
                    
                    // todo: does it make sense to also register them when no push permission was given?
                    
                    self.registerNotifications()
                    
                    completion()
                    
                }
            }
            
            alert.addAction(proceedAction)
            
            UIViewController.topViewController()?.present(alert, animated: true)
            
            if Bundle.main.isRunningUnitTests {
                completion()
            }
            
        } else {
            completion()
        }
        
    }
    
    open func shouldHaveNotifications() -> Bool {
        return false
    }
    
    open func registerNotifications() {
        
    }
    
    open var deepLinkIdentifier: String {
        return studyIdentifier
    }

    /// Query parameter that identifies the participant in a study activation link.
    open var deepLinkParticipantQueryParameter: String {
        return "uuid"
    }

    /// Stored participant identifier used to recognize repeated study activation links.
    open var deepLinkParticipantIdentifier: String? {
        return publicUserIdentifier
    }
    
    // MARK: - UploadsStudyData -
    
    public func studyDirectory(type: StudyDataDirectoryType = .working) -> URL {
        
        let fileManager = FileManager.default
        let studyDirectoryURL = baseDirectory
            .appendingPathComponent("OpenResearchKit/Studies", isDirectory: true)
            .appendingPathComponent(studyIdentifier, isDirectory: true)
            .appendingPathComponent(type.directoryName, isDirectory: true)
        
        // Ensure the directory exists
        do {
            try fileManager.createDirectory(
                at: studyDirectoryURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
        } catch {
            Logger.research.error("Failed to create study directory: \(error)")
        }
        
        return studyDirectoryURL
        
    }
    
    public func appendNewJSONObjects(newObjects: [[String: JSONConvertible]]) {
        appendNewJSONObjectsIfConsented(newObjects: newObjects)
    }

    private func appendNewJSONObjectsIfConsented(newObjects: [[String: JSONConvertible]]) {
        guard hasUserGivenConsent else { return }

        let fileURL = jsonDataFilePath
        var coordinatorError: NSError?
        var writeError: Error?

        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinatorError) { url in
            do {
                var existing = readJSONFile(at: url)
                existing.append(contentsOf: newObjects)
                let data = try JSONSerialization.data(withJSONObject: existing, options: .prettyPrinted)
                try data.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let error = coordinatorError ?? writeError {
            Logger.research.error("Failed to record data for study \(self.studyIdentifier): \(String(describing: error), privacy: .public)")
            return
        }

        self.uploadIfNecessary()
    }
    
    internal func resetLocalJSONFile() throws {
        let fileURL = jsonDataFilePath
        var coordinatorError: NSError?
        var removeError: Error?

        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forDeleting, error: &coordinatorError) { url in
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    removeError = error
                }
            }
        }

        if let error = coordinatorError ?? removeError {
            throw error
        }
    }
    
    internal var JSONFile: [[String: Any]] {
        readJSONFile(at: jsonDataFilePath)
    }

    private func readJSONFile(at url: URL) -> [[String: Any]] {
        if let jsonData = try? Data(contentsOf: url),
           let decoded = try? JSONSerialization.jsonObject(with: jsonData, options: []),
           let json = decoded as? [[String: Any]] {
            return json
        }

        return []
    }
    
    private var mainFileName: String {
        "study-\(studyIdentifier)-\(userIdentifier).json"
    }
    
    private var jsonDataFilePath: URL {
        return baseDirectory.appendingPathComponent(mainFileName)
    }
    
    internal var baseDirectory: URL {
        
        if let sharedAppGroupIdentifier {
            let fileManager = FileManager.default
            return fileManager.containerURL(forSecurityApplicationGroupIdentifier: sharedAppGroupIdentifier)!
        }
        
        return URL(fileURLWithPath: NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0])
    }
    
    // MARK: - Upload
    
    /// Whether a new snapshot of the study data is due.
    ///
    /// This only decides when the main study file is copied into a new upload batch.
    /// Pending batches are uploaded independently of it, see `uploadPendingFiles()`.
    open func shouldCreateSnapshot() -> Bool {
        
        // Without consent no data is collected, so no snapshot is created.
        if !hasUserGivenConsent {
            return false
        }
        
        // If no snapshot was ever created, one is due.
        guard let lastSnapshotDate = lastSnapshotDate ?? lastSuccessfulUploadDate else {
            return true
        }
        
        // While the study is active, a snapshot is due once per upload frequency.
        if isActive {
            return uploadConfiguration.isUploadDue(lastUpload: lastSnapshotDate)
        }

        return false

    }

    /// Copies the study data into a new upload batch for the given date.
    ///
    /// Override this to stage additional files in the same batch; call `super` to stage the main study file.
    open func createSnapshot(date: Date) throws {
        try copyMainJSONToUpload(date: date)
    }

    /// Creates a snapshot when one is due, then uploads all pending data.
    ///
    /// Uploading does not depend on whether a snapshot was created: every call retries all batches
    /// that are still pending, for example after an earlier attempt failed without a connection.
    open func uploadIfNecessary() {

        if shouldCreateSnapshot() {
            do {
                try createSnapshot(date: dateGenerator.generate())
            } catch {
                Logger.research.error("Failed to create a snapshot for study \(self.studyIdentifier): \(String(describing: error), privacy: .public)")
            }
        }

        uploadPendingFiles()

    }

    /// Uploads all pending batches of this study in the background, newest first.
    ///
    /// Does nothing when no data is pending. Calls made while an upload pass is running are combined
    /// into a single follow-up pass, so new batches are picked up without sending a request per call.
    /// Files the server permanently rejected are not retried by this method until the next app launch;
    /// `uploadRemainingPendingFiles()` still retries them.
    /// - Returns: The background task, which finishes once its upload pass ran or was combined into another.
    @discardableResult
    public func uploadPendingFiles() -> Task<Void, Never> {

        // Checking the upload folder touches the file system, so it is kept off the calling thread.
        // Default priority: a low priority can delay the upload of a new snapshot by seconds when the device is busy.
        return Task.detached {
            guard !self.studyFileManager.isUploadFolderEmpty(study: self) else {
                return
            }

            do {
                try await self.studyFileManager.uploadPendingStudyFolder(study: self)
            } catch {
                Logger.research.error("Failed to upload pending files for study \(self.studyIdentifier): \(String(describing: error), privacy: .public)")
            }
        }

    }

    /// Whether upload passes remove batch directories once all their files are uploaded.
    ///
    /// Override this to return `false` when another component expects its upload directory to stay in place.
    open var removesEmptyUploadDirectories: Bool {
        true
    }

    /// When a file of this study was last uploaded successfully.
    public var lastSuccessfulUploadDate: Date? {
        return store.get(Study.Keys.LastSuccessfulUploadDate, type: Date.self)
    }

    /// When the newest snapshot of the main study file was staged for upload.
    /// This date, not the last successful upload, decides when the next snapshot is due.
    public var lastSnapshotDate: Date? {
        return store.get(Study.Keys.LastSnapshotDate, type: Date.self)
    }

    internal func updateUploadDate(newDate: Date? = nil) {

        let date = newDate ?? dateGenerator.generate()

        store.update(Study.Keys.LastSuccessfulUploadDate, value: date)
        publishChangesOnMain()

    }

    public func markUploadSuccessful(newDate: Date? = nil) {
        self.updateUploadDate(newDate: newDate)
    }

    /// Copies the main study file into the upload batch for `date` (default: now) and returns the batch directory.
    @discardableResult
    public func copyMainJSONToUpload(date: Date? = nil) throws -> URL {

        let date = date ?? dateGenerator.generate()
        let destinationDirectory = try writeMainJSONSnapshot(date: date)

        store.updateValue(Study.Keys.LastSnapshotDate, type: Date.self) { current in
            if let current, date <= current {
                return
            }
            current = date
        }

        return destinationDirectory
        
    }

    /// Writes the main study file into the batch directory for `date`.
    ///
    /// An upload pass running at the same time removes batch directories that are empty, which can remove
    /// the new directory before the file is written into it. The directory is then created again.
    private func writeMainJSONSnapshot(date: Date) throws -> URL {
        var attempt = 0
        while true {
            attempt += 1
            let destinationDirectory = try studyFileManager.uploadBatchDirectory(study: self, date: date)
            do {
                try copyMainJSON(to: destinationDirectory)
                return destinationDirectory
            } catch where attempt < 3 && !FileManager.default.fileExists(atPath: destinationDirectory.path) {
                Logger.research.info("Upload batch directory was removed while writing a snapshot; creating it again.")
            }
        }
    }

    internal func copyMainJSONToWorkingDirectory() throws {

        try copyMainJSON(to: studyDirectory(type: .working))

    }

    private func copyMainJSON(to destinationDirectory: URL) throws {

        let fileManager = FileManager.default
        let destination = destinationDirectory.appendingPathComponent(mainFileName)

        if fileManager.fileExists(atPath: jsonDataFilePath.path) {
            try Data(contentsOf: jsonDataFilePath).write(to: destination, options: .atomic)
        } else {
            try Data("[]".utf8).write(to: destination, options: .atomic)
            Logger.research.info("Created an empty main JSON snapshot because the study has no recorded data yet.")
        }

    }
    
    public func uploadRemainingPendingFiles() async throws {
        try await studyFileManager.uploadStudyFolder(study: self)
    }
    
    // MARK: - HasTerminationSurvey
    
    open var terminationBannerView: AnyView {
        StudyBannerInvitation(study: self, surveyType: .completion)
            .toAnyView()
    }
    
    // MARK: - Detail View -
    
    /// Optional action shown in the study detail screen before participation starts.
    /// Override this for studies that need a custom enrollment flow instead of the default survey presentation.
    open var studyDetailStartParticipationAction: AnyView? {
        guard !hasUserGivenConsent, introductorySurveyURL != nil else {
            return nil
        }
        
        return Button("Start participation") {
            StudyPresenter.show(study: self, surveyType: .introductory)
        }
        .toAnyView()
    }
    
    /// Determines if the termination button should be shown in the detail screen of the study in the settings.
    /// Mostly relevant for long-term studies affecting the user experience.
    open var shouldShowTerminationButton: Bool {
        return false
    }

    /// Determines if users should be able to export local study data from package-provided debug actions.
    ///
    /// The action is only shown while the advanced settings are unlocked, regardless of this value.
    open func shouldShowStudyDataExportAction() -> Bool {
        return true
    }

    /// Determines if users should be able to force-upload staged study data from package-provided debug actions.
    ///
    /// The action is only shown while the advanced settings are unlocked, regardless of this value.
    open func shouldShowStudyDataForceUploadAction() -> Bool {
        return true
    }
    
    open func studySpecificInfoView() -> AnyView? {
        return nil
    }
    
}

extension Study {
    
    public func publishChangesOnMain(completion: @escaping () -> Void = {}) {
        DispatchQueue.main.async {
            self.objectWillChange.send()
            completion()
        }
    }
    
    public func publishChangesOnMain() {
        self.publishChangesOnMain(completion: {})
    }
    
}


extension Study {
    
    public static func filterCompleted(studies: [Study]) -> [Study] {
        
        return studies
            .filter {
                $0.isCompleted || $0.wasTerminatedBeforeCompletion
            }
        
    }
    
    public static func filterDismissed(studies: [Study]) -> [Study] {
        return studies
            .filter {
                $0.isDismissedByUser
            }
    }

}

// MARK: - Keys -

extension Study {
    
    struct Keys {
        static let UserConsentDate = "userConsentDate"
        static let HasCompletedMidSurvey = "hasCompletedMidSurvey"
        static let CompletedMidStudySurveyIdentifiers = "completedMidStudySurveyIdentifiers"
        static let RegisteredMidStudySurveyNotificationIdentifiers = "registeredMidStudySurveyNotificationIdentifiers"
        static let IsDismissedByUser = "isDismissedByUser"
        static let TerminatedByUserDate = "terminatedByUserDate"
        static let HasCompletedTerminationSurvey = "hasCompletedTerminationSurvey"
        static let AssignedGroup = "assignedGroup"
        static let LastSuccessfulUploadDate = "lastSuccessfulUploadDate"
        static let LastSnapshotDate = "lastSnapshotDate"
        static let LocalUserIdentifier = "localUserIdentifier"
        static let PublicUserIdentifier = "publicUserIdentifier"
        static let CompletionDate = "completionDate"
        static let IntroSurveyCompletionDate = "introSurveyCompletionDate"
        static let AdvancedSettingsLocked = "advancedSettingsLocked"
    }
    
}
