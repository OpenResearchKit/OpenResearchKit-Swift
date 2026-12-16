//
//  StudyUploadSnapshotTimerTests.swift
//  OpenResearchKit
//

import Foundation
import Testing

@testable import OpenResearchKit

/// Answers upload calls from a script. Calls beyond the script get the fallback outcome.
private actor ScriptedUploadClient: MockAPIClient {

    enum Outcome {
        case accept
        case status(Int)
        case noConnection
    }

    private var script: [Outcome]
    private var fallback: Outcome
    private let delay: UInt64
    private(set) var callCount = 0

    /// Runs during every upload call, before it is answered.
    private var onCall: (@Sendable () -> Void)?

    init(_ script: [Outcome] = [], fallback: Outcome = .accept, delay: UInt64 = 0) {
        self.script = script
        self.fallback = fallback
        self.delay = delay
    }

    func setOnCall(_ onCall: (@Sendable () -> Void)?) {
        self.onCall = onCall
    }

    func setFallback(_ fallback: Outcome) {
        self.fallback = fallback
    }

    func uploadStudyFile(_ input: Operations.UploadStudyFile.Input) async throws -> Operations.UploadStudyFile.Output {
        callCount += 1
        let outcome = script.isEmpty ? fallback : script.removeFirst()
        onCall?()

        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }

        switch outcome {
        case .accept:
            return .ok(.init(body: .json(.init(result: .init(success: true)))))
        case .status(let status):
            return .undocumented(statusCode: status, .init())
        case .noConnection:
            throw URLError(.notConnectedToInternet)
        }
    }
}

/// Configured like the Neural Imaging study: 14 days, daily snapshot, no conclusion survey, acknowledgement required.
private final class SnapshotTimerStudy: LongTermStudy {

    /// Appending data only triggers an upload once the test has prepared its state.
    var automaticUploads = false

    /// Batch name and row count of every file handed to the uploader, in order.
    @MainActor private(set) var uploadAttempts: [(batch: String, rows: Int)] = []

    /// Number of times `didFinishAllPendingUploads()` was called.
    @MainActor private(set) var didFinishAllPendingUploadsCallCount = 0

    @MainActor var onDidUpload: (() async throws -> Void)?
    @MainActor var onDidFinish: (() async throws -> Void)?

    /// When set, `createSnapshot(date:)` stages an additional file with this name in the batch.
    var extraSnapshotFileName: String?

    /// Runs before files are handed to the uploader.
    @MainActor var onWillUpload: (([URL]) -> Void)?

    /// Mirrors a study whose upload directories must stay in place, like the Stanford study.
    var keepsEmptyUploadDirectories = false

    override var requiresCompletionAcknowledgement: Bool { true }

    override var removesEmptyUploadDirectories: Bool { !keepsEmptyUploadDirectories }

    override func createSnapshot(date: Date) throws {
        try super.createSnapshot(date: date)
        if let extraSnapshotFileName {
            let batch = try studyFileManager.uploadBatchDirectory(study: self, date: date)
            try Data("[]".utf8).write(to: batch.appendingPathComponent(extraSnapshotFileName), options: .atomic)
        }
    }

    override func shouldHaveNotifications() -> Bool { false }

    override func uploadIfNecessary() {
        if automaticUploads {
            super.uploadIfNecessary()
        }
    }

    @MainActor
    override func willUploadStudyFiles(_ files: [URL]) {
        onWillUpload?(files)
        for file in files {
            let rows = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])?.count ?? -1
            uploadAttempts.append((file.deletingLastPathComponent().lastPathComponent, rows))
        }
    }

    override func didUploadStudyFolder() async throws {
        let action = await MainActor.run {
            let action = onDidUpload
            onDidUpload = nil
            return action
        }
        try await action?()
    }

    override func didFinishAllPendingUploads() async throws {
        let action = await MainActor.run {
            didFinishAllPendingUploadsCallCount += 1
            let action = onDidFinish
            onDidFinish = nil
            return action
        }
        try await action?()
    }

    static func make(client: ScriptedUploadClient) -> SnapshotTimerStudy {
        SnapshotTimerStudy(
            studyIdentifier: "SnapshotTimer-\(UUID().uuidString)",
            studyInformation: StudyInformation(title: "Timer", subtitle: "Timer", contactEmail: "test@example.com", image: nil),
            uploadConfiguration: UploadConfiguration(
                serverURL: URL(string: "https://example.org")!,
                uploadFrequency: day,
                apiKey: ""
            ),
            duration: 14 * day,
            introductorySurveyURL: nil,
            concludingSurveyURL: nil,
            clientFactory: { _ in client }
        )
    }

    /// A study in its active period with `rows` recorded rows and nothing staged or uploaded.
    static func makeRunning(client: ScriptedUploadClient, rows: Int = 1) -> SnapshotTimerStudy {
        let study = make(client: client)
        study.setConsent(Date().addingTimeInterval(-2 * day))
        study.appendRows(rows)
        return study
    }

    /// Moves the consent so that the study period ended two hours ago.
    func endStudyPeriod() -> Date {
        let studyEnd = Date().addingTimeInterval(-2 * hour)
        setConsent(studyEnd.addingTimeInterval(-duration))
        return studyEnd
    }

    /// Moves the newest snapshot back by more than the upload frequency so the next trigger creates one.
    func markSnapshotDue() {
        store.update(Study.Keys.LastSnapshotDate, value: Date().addingTimeInterval(-25 * hour))
    }

    func setConsent(_ date: Date) {
        store.update(Study.Keys.UserConsentDate, value: date)
    }

    func appendRows(_ count: Int) {
        appendNewJSONObjects(newObjects: (0..<count).map { ["event": "row-\($0)"] })
    }

    /// The visible files of an upload batch directory.
    func files(in batch: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: batch.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map { batch.appendingPathComponent($0) }
    }

    var pendingBatches: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: studyDirectory(type: .upload).path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted()
    }
}

private let hour: TimeInterval = 3600
private let day: TimeInterval = 24 * hour

private func awaitAll(_ tasks: [Task<Void, Never>]) async {
    for task in tasks {
        await task.value
    }
}

/// Waits until `condition` holds. The timeout only matters on failure, so it is generous for loaded test runs.
private func waitUntil(_ condition: @escaping () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(15)

    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }

    return await condition()
}

@Suite("Snapshot timer and upload operations")
struct StudyUploadSnapshotTimerTests {

    @Test("uploadIfNecessary creates a due snapshot and uploads every pending batch, newest first")
    func uploadIfNecessaryUploadsAllPendingBatches() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-25 * hour))
        study.appendRows(2)
        let olderBatch = try #require(study.pendingBatches.first)

        study.automaticUploads = true
        study.uploadIfNecessary()

        #expect(await waitUntil { study.pendingBatches.isEmpty })
        let attempts = await study.uploadAttempts
        #expect(attempts.map(\.rows) == [3, 1])
        #expect(attempts.last?.batch == olderBatch)
        #expect(await waitUntil { await study.didFinishAllPendingUploadsCallCount == 1 })
        #expect(!study.shouldCreateSnapshot())
    }

    @Test("A failed upload is retried on the next trigger without creating another snapshot")
    func failedUploadIsRetriedWithoutNewSnapshot() async throws {
        let client = ScriptedUploadClient([.noConnection, .noConnection])
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        study.automaticUploads = true
        study.uploadIfNecessary()
        #expect(await waitUntil { await client.callCount == 1 })

        let snapshotDate = study.lastSnapshotDate
        #expect(study.pendingBatches.count == 1)
        #expect(study.lastSuccessfulUploadDate == nil)
        #expect(!study.shouldCreateSnapshot())

        // Appending within the upload interval retries the pending batch but does not stage another one.
        study.appendRows(3)
        #expect(await waitUntil { await client.callCount == 2 })
        #expect(study.pendingBatches.count == 1)
        #expect(study.lastSnapshotDate == snapshotDate)

        // Back online, the next trigger uploads it.
        study.uploadIfNecessary()
        #expect(await waitUntil { study.pendingBatches.isEmpty })
        #expect(await client.callCount == 3)
        #expect(Set(await study.uploadAttempts.map(\.batch)).count == 1)
        #expect(study.lastSnapshotDate == snapshotDate)
    }

    @Test("Triggers without pending data send no request")
    func triggerWithoutPendingDataSendsNothing() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload()
        try await study.uploadRemainingPendingFiles()
        #expect(await client.callCount == 1)

        #expect(!study.shouldCreateSnapshot())
        await awaitAll((0..<5).map { _ in study.uploadPendingFiles() })

        #expect(await client.callCount == 1)
        #expect(await study.didFinishAllPendingUploadsCallCount == 1)
    }

    @Test("Triggers during a running upload are combined into one follow-up pass")
    func triggersDuringRunningUploadAreCoalesced() async throws {
        let client = ScriptedUploadClient(fallback: .noConnection, delay: 150_000_000)
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload()

        await awaitAll((0..<20).map { _ in study.uploadPendingFiles() })

        // One running pass plus at most one follow-up pass, each trying the single pending file once.
        let calls = await client.callCount
        #expect((1...2).contains(calls))
        #expect(study.pendingBatches.count == 1)
    }

    @Test("A batch staged while an upload runs is sent by the follow-up pass")
    func batchStagedDuringUploadIsPickedUp() async throws {
        let client = ScriptedUploadClient(delay: 150_000_000)
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-2 * hour))
        study.automaticUploads = true
        study.uploadPendingFiles()
        try await Task.sleep(nanoseconds: 50_000_000)

        try study.copyMainJSONToUpload(date: Date())
        study.uploadPendingFiles()

        #expect(await waitUntil { study.pendingBatches.isEmpty })
        #expect(await client.callCount == 2)
    }

    @Test("Automatic retries skip a permanently rejected file until an explicit sweep")
    func automaticRetriesSkipPermanentlyRejectedFile() async throws {
        let client = ScriptedUploadClient([.status(422)], fallback: .accept)
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        study.automaticUploads = true
        study.uploadIfNecessary()
        #expect(await waitUntil { await client.callCount == 1 })
        #expect(study.pendingBatches.count == 1)

        for _ in 0..<3 {
            await study.uploadPendingFiles().value
        }
        #expect(await client.callCount == 1)

        try await study.uploadRemainingPendingFiles()
        #expect(await client.callCount == 2)
        #expect(study.pendingBatches.isEmpty)
    }

    @Test("A successful upload of an old snapshot does not postpone the next snapshot")
    func staleUploadDoesNotPostponeNextSnapshot() async throws {
        let client = ScriptedUploadClient([.noConnection, .accept])
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        let now = Date()
        try study.copyMainJSONToUpload(date: now.addingTimeInterval(-30 * hour))
        try study.copyMainJSONToUpload(date: now.addingTimeInterval(-25 * hour))

        // Newest batch fails, older batch succeeds.
        await #expect(throws: UploadError.self) {
            try await study.studyFileManager.uploadStudyFolder(study: study)
        }

        #expect(study.pendingBatches.count == 1)
        #expect(study.lastSuccessfulUploadDate != nil)
        #expect(study.shouldCreateSnapshot())
    }

    @Test("An old snapshot uploaded after the study end leaves the final snapshot due")
    func staleUploadAfterStudyEndKeepsFinalSnapshotDue() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-22 * hour))
        study.appendRows(2)
        _ = study.endStudyPeriod()

        // App-launch backlog sweep sends the old snapshot before any foreground trigger.
        try await study.uploadRemainingPendingFiles()

        #expect(study.pendingBatches.isEmpty)
        #expect(study.shouldCreateSnapshot())

        study.automaticUploads = true
        study.uploadIfNecessary()

        #expect(await waitUntil { await client.callCount == 2 && study.pendingBatches.isEmpty })
        #expect(await study.uploadAttempts.map(\.rows) == [1, 3])
        #expect(!study.shouldCreateSnapshot())
    }

    @Test("Remaining-files sweep uploads batches newest first")
    func newestBatchUploadsFirst() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        let now = Date()
        for hoursAgo in [3.0, 1.0, 2.0] {
            try study.copyMainJSONToUpload(date: now.addingTimeInterval(-hoursAgo * hour))
        }
        let staged = study.pendingBatches

        try await study.studyFileManager.uploadStudyFolder(study: study)

        #expect(staged.count == 3)
        #expect(await study.uploadAttempts.map(\.batch) == staged.reversed())
    }

    @Test("Concurrent folder sweeps upload each file once and notify completion once")
    func concurrentPassesUploadEachFileOnce() async throws {
        let client = ScriptedUploadClient(delay: 100_000_000)
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        let now = Date()
        try study.copyMainJSONToUpload(date: now.addingTimeInterval(-1 * hour))
        try study.copyMainJSONToUpload(date: now)

        async let first: Void = study.studyFileManager.uploadStudyFolder(study: study)
        async let second: Void = study.studyFileManager.uploadStudyFolder(study: study)
        _ = try await (first, second)

        #expect(await client.callCount == 2)
        #expect(study.pendingBatches.isEmpty)
        #expect(await study.didFinishAllPendingUploadsCallCount == 1)
    }

    @Test("Staging an older snapshot does not move lastSnapshotDate backwards")
    func olderSnapshotDoesNotRegressLastSnapshotDate() throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        let newerDate = Date()
        let olderDate = newerDate.addingTimeInterval(-2 * hour)

        try study.copyMainJSONToUpload(date: newerDate)
        try study.copyMainJSONToUpload(date: olderDate)

        #expect(study.lastSnapshotDate == newerDate)
    }

    @Test("Upload queue recovers after a structural directory error")
    func queueRecoversAfterStructuralError() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        let invalidBatch = study.studyDirectory(type: .upload).appendingPathComponent("not-a-batch", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidBatch, withIntermediateDirectories: true)

        await #expect(throws: StudyFileError.self) {
            try await study.studyFileManager.uploadStudyFolder(study: study)
        }

        try FileManager.default.removeItem(at: invalidBatch)
        try study.copyMainJSONToUpload()

        try await study.studyFileManager.uploadStudyFolder(study: study)

        #expect(await client.callCount == 1)
        #expect(study.pendingBatches.isEmpty)
    }

    @Test("Reset clears lastSnapshotDate")
    func resetClearsLastSnapshotDate() throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload()
        #expect(study.lastSnapshotDate != nil)

        try study.reset()

        #expect(study.lastSnapshotDate == nil)
    }

}

@Suite("Finishing participation")
struct StudyFinishParticipationTests {

    @Test("Finish sends the final snapshot and completes the study")
    func finishUploadsFinalSnapshot() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 2)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-10 * hour))
        try await study.uploadRemainingPendingFiles()
        study.appendRows(1)
        _ = study.endStudyPeriod()

        #expect(try await study.finishParticipation())

        #expect(study.isCompleted)
        #expect(study.pendingBatches.isEmpty)
        #expect(await study.uploadAttempts.map(\.rows) == [2, 3])
    }

    @Test("Finish stays pending without a connection and retries the same snapshot")
    func finishBlocksWithoutConnection() async throws {
        let client = ScriptedUploadClient([.noConnection])
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        _ = study.endStudyPeriod()

        await #expect(throws: (any Error).self) {
            try await study.finishParticipation()
        }

        #expect(!study.isCompleted)
        #expect(study.isAwaitingCompletionAcknowledgement)
        #expect(study.pendingBatches.count == 1)

        #expect(try await study.finishParticipation())

        #expect(study.isCompleted)
        #expect(await client.callCount == 2)
        #expect(Set(await study.uploadAttempts.map(\.batch)).count == 1)
    }

    @Test("Finish stays pending on transient errors (503, 408, 429) and completes on retry", arguments: [503, 408, 429])
    func finishBlocksOnTransientStatus(statusCode: Int) async throws {
        let client = ScriptedUploadClient([.status(statusCode)])
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        _ = study.endStudyPeriod()

        await #expect(throws: (any Error).self) {
            try await study.finishParticipation()
        }

        #expect(!study.isCompleted)
        #expect(study.isAwaitingCompletionAcknowledgement)
        #expect(study.pendingBatches.count == 1)

        #expect(try await study.finishParticipation())

        #expect(study.isCompleted)
        #expect(study.pendingBatches.isEmpty)
        #expect(await client.callCount == 2)
    }

    @Test("Finish needs no request when the final snapshot was already uploaded")
    func finishWithNothingPendingNeedsNoRequest() async throws {
        let client = ScriptedUploadClient([.accept], fallback: .noConnection)
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        _ = study.endStudyPeriod()
        try study.copyMainJSONToUpload()
        try await study.uploadRemainingPendingFiles()

        #expect(try await study.finishParticipation())

        #expect(study.isCompleted)
        #expect(await client.callCount == 1)
    }

    @Test("Finish uses the createSnapshot hook")
    func finishUsesCreateSnapshotHook() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        study.extraSnapshotFileName = "extra.json"
        _ = study.endStudyPeriod()

        #expect(try await study.finishParticipation())

        #expect(await client.callCount == 2)
        #expect(study.pendingBatches.isEmpty)
    }

    @Test("Finish completes when the server permanently rejects the file, which stays queued")
    func finishCompletesWhenServerRejects() async throws {
        let client = ScriptedUploadClient([.status(422)])
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        _ = study.endStudyPeriod()

        #expect(try await study.finishParticipation())

        #expect(study.isCompleted)
        #expect(study.pendingBatches.count == 1)
    }

    @Test("Finish stays pending when one batch is permanently rejected and another fails transiently")
    func finishBlocksOnMixedPermanentAndTransientFailures() async throws {
        // First pass: newest batch (final) gets 422, older batch fails offline -> must block.
        // Second pass: newest batch gets 422, older batch succeeds -> only 422 remains -> completes.
        let client = ScriptedUploadClient([.status(422), .noConnection, .status(422), .accept])
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-10 * hour))
        study.appendRows(1)
        _ = study.endStudyPeriod()

        await #expect(throws: UploadError.self) {
            try await study.finishParticipation()
        }

        #expect(!study.isCompleted)
        #expect(study.pendingBatches.count == 2)

        #expect(try await study.finishParticipation())

        #expect(study.isCompleted)
        #expect(study.pendingBatches.count == 1)
    }

    @Test("Finish sends a final snapshot when only an upload date from an older build exists")
    func finishIgnoresUploadDateWithoutSnapshotDate() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        _ = study.endStudyPeriod()
        study.markUploadSuccessful(newDate: Date())

        #expect(study.lastSnapshotDate == nil)
        #expect(!study.shouldCreateSnapshot())

        #expect(try await study.finishParticipation())

        #expect(study.isCompleted)
        #expect(await client.callCount == 1)
    }

    @Test("Finish does nothing while the study period is running")
    func finishDoesNothingDuringStudyPeriod() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client)
        defer { try? study.reset() }

        #expect(try await study.finishParticipation() == false)

        #expect(!study.isCompleted)
        #expect(await client.callCount == 0)
    }

}

@Suite("Framework upload and conclusion integration")
struct StudyFrameworkIntegrationTests {

    @Test("End-to-end study lifecycle through registry, backlog sweep, offline retry, and completion")
    @MainActor
    func fullStudyLifecycleWithRegistry() async throws {
        // Call 1 (Day 0 snapshot): accept
        // Call 2 (Day 1 snapshot, offline): noConnection
        // Call 3 (Day 1 retry on the next trigger): accept
        // Call 4 (Day 2 snapshot): accept
        // Call 5 (app launch sweep of a manually staged batch): accept
        // Call 6 (finishParticipation offline): noConnection
        // Call 7 (finishParticipation retry): accept
        let client = ScriptedUploadClient([.accept, .noConnection, .accept, .accept, .accept, .noConnection, .accept])
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        let registry = StudyRegistry(studies: [study])
        #expect(registry.currentActiveStudy === study)
        study.automaticUploads = true

        // Day 0: the first trigger creates and uploads a snapshot.
        study.uploadIfNecessary()
        #expect(await waitUntil { study.pendingBatches.isEmpty })

        // Day 1: the snapshot fails offline and stays queued; the next trigger retries it.
        study.markSnapshotDue()
        study.appendRows(2)
        #expect(await waitUntil { await client.callCount == 2 })
        #expect(study.pendingBatches.count == 1)
        study.uploadIfNecessary()
        #expect(await waitUntil { study.pendingBatches.isEmpty })
        #expect(await client.callCount == 3)

        // Day 2: another snapshot.
        study.markSnapshotDue()
        study.appendRows(3)
        #expect(await waitUntil { await client.callCount == 4 && study.pendingBatches.isEmpty })
        study.automaticUploads = false
        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-1 * hour))

        // App launch sweep drains remaining pending files across registered studies.
        let sweepManager = StudyFileManager(
            studiesProvider: { registry.studies },
            uploader: StudyDataUploader(client: client)
        )
        try await sweepManager.uploadAllRemainingFiles()
        #expect(study.pendingBatches.isEmpty)
        #expect(await client.callCount == 5)

        // Study period ends: stays active in registry until participant finishes.
        study.appendRows(4)
        study.markSnapshotDue()
        _ = study.endStudyPeriod()
        #expect(study.isAwaitingCompletionAcknowledgement)
        #expect(registry.currentActiveStudy === study)

        // Finish fails offline: stays pending and active in registry.
        await #expect(throws: UploadError.self) {
            try await study.finishParticipation()
        }
        #expect(!study.isCompleted)
        #expect(study.pendingBatches.count == 1)
        #expect(registry.currentActiveStudy === study)

        // Finish retry succeeds: reuses staged final snapshot, completes study, clears active study.
        #expect(try await study.finishParticipation())
        #expect(study.isCompleted)
        #expect(study.pendingBatches.isEmpty)
        #expect(registry.currentActiveStudy == nil)
        #expect(await client.callCount == 7)
        #expect(study.uploadAttempts.last?.rows == 10)
    }

    @Test("Concurrent automatic and explicit sweeps upload every file exactly once")
    func concurrentAutomaticAndExplicitSweeps() async throws {
        let client = ScriptedUploadClient(delay: 100_000_000)
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        let now = Date()
        try study.copyMainJSONToUpload(date: now.addingTimeInterval(-2 * hour))
        study.appendRows(2)
        try study.copyMainJSONToUpload(date: now)

        async let automatic = study.studyFileManager.uploadPendingStudyFolder(study: study)
        async let sweep: Void = study.uploadRemainingPendingFiles()
        _ = try await (automatic, sweep)

        #expect(await client.callCount == 2)
        #expect(study.pendingBatches.isEmpty)
        #expect(await study.didFinishAllPendingUploadsCallCount == 1)
    }

    @Test("Callbacks can trigger another upload pass without deadlocking", .timeLimit(.minutes(1)))
    func callbacksCanTriggerAnotherSweepWithoutDeadlock() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        let now = Date()
        try study.copyMainJSONToUpload(date: now.addingTimeInterval(-1 * hour))

        await MainActor.run {
            study.onDidUpload = { [unowned study] in
                try study.copyMainJSONToUpload(date: now)
                try await study.uploadRemainingPendingFiles()
            }
            study.onDidFinish = { [unowned study] in
                try await study.uploadRemainingPendingFiles()
            }
        }

        try await study.uploadRemainingPendingFiles()

        #expect(await client.callCount == 2)
        #expect(study.pendingBatches.isEmpty)
    }

    @Test("Uploads for different studies run concurrently without blocking each other", .timeLimit(.minutes(1)))
    func separateStudiesUploadInParallel() async throws {
        actor Gate {
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var didStart = false
            private var isReleased = false

            func markStartedAndWait() async {
                didStart = true
                startedContinuation?.resume()
                startedContinuation = nil
                if !isReleased {
                    await withCheckedContinuation { releaseContinuation = $0 }
                }
            }

            func waitUntilStarted() async {
                if !didStart {
                    await withCheckedContinuation { startedContinuation = $0 }
                }
            }

            func release() {
                isReleased = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        actor GatedClient: MockAPIClient {
            let gate: Gate
            private(set) var callCount = 0
            init(gate: Gate) { self.gate = gate }
            func uploadStudyFile(_ input: Operations.UploadStudyFile.Input) async throws -> Operations.UploadStudyFile.Output {
                callCount += 1
                await gate.markStartedAndWait()
                return .ok(.init(body: .json(.init(result: .init(success: true)))))
            }
        }

        let gate = Gate()
        let gatedClient = GatedClient(gate: gate)
        let fastClient = ScriptedUploadClient()
        let slowStudy = SnapshotTimerStudy(
            studyIdentifier: "SnapshotTimer-Slow-\(UUID().uuidString)",
            studyInformation: StudyInformation(title: "Slow", subtitle: "Slow", contactEmail: "test@example.com", image: nil),
            uploadConfiguration: UploadConfiguration(serverURL: URL(string: "https://example.org")!, uploadFrequency: day, apiKey: ""),
            duration: 14 * day,
            introductorySurveyURL: nil,
            concludingSurveyURL: nil,
            clientFactory: { _ in gatedClient }
        )
        slowStudy.setConsent(Date().addingTimeInterval(-2 * day))
        slowStudy.appendRows(1)
        let fastStudy = SnapshotTimerStudy.makeRunning(client: fastClient)
        defer {
            try? slowStudy.reset()
            try? fastStudy.reset()
        }

        try slowStudy.copyMainJSONToUpload()
        try fastStudy.copyMainJSONToUpload()

        let slowTask = Task { try await slowStudy.uploadRemainingPendingFiles() }
        await gate.waitUntilStarted()

        // Must complete while slowStudy is still blocked inside its upload.
        try await fastStudy.uploadRemainingPendingFiles()
        #expect(await fastClient.callCount == 1)

        await gate.release()
        try await slowTask.value
        #expect(await gatedClient.callCount == 1)
    }

    @Test("Concurrent appends to the main JSON file keep every row")
    func concurrentAppendsKeepAllRows() async {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 0)
        defer { try? study.reset() }
        _ = study.userIdentifier

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    study.appendNewJSONObjects(newObjects: [["event": "concurrent-\(index)"]])
                }
            }
        }

        let events = Set(study.JSONFile.compactMap { $0["event"] as? String })
        #expect(events.count == 50)
    }

    @Test("Direct upload and uploadBatch wait for a running sweep and do not duplicate uploads")
    func directUploadAndBatchWaitForRunningSweep() async throws {
        let client = ScriptedUploadClient(delay: 150_000_000)
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        let batch = try study.copyMainJSONToUpload()
        let file = try #require(
            FileManager.default.contentsOfDirectory(at: batch, includingPropertiesForKeys: nil).first
        )

        let sweep = Task { try await study.uploadRemainingPendingFiles() }
        try await Task.sleep(nanoseconds: 30_000_000)

        async let directBatch = study.studyFileManager.uploadBatch(study: study, batchDirectory: batch)
        async let directFile: Void = study.studyFileManager.upload(study: study, file: file)

        try await sweep.value
        #expect(try await directBatch == false)
        try await directFile
        #expect(await client.callCount == 1)
    }

}

/// Use cases of the split between snapshots, which are created only when due, and uploads, which retry every
/// pending batch whenever the app has a chance.
@Suite("Snapshot and upload use cases")
struct StudySnapshotUploadUseCaseTests {

    // MARK: - When snapshots are created

    @Test("Without consent no snapshot is created and nothing is sent")
    func noSnapshotWithoutConsent() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.make(client: client)
        defer { try? study.reset() }

        study.automaticUploads = true
        study.uploadIfNecessary()
        await study.uploadPendingFiles().value

        #expect(!study.shouldCreateSnapshot())
        #expect(study.pendingBatches.isEmpty)
        #expect(study.lastSnapshotDate == nil)
        #expect(await client.callCount == 0)
    }

    @Test("The first event creates one snapshot, further events on the same day create none")
    func oneSnapshotPerDay() async throws {
        let client = ScriptedUploadClient(fallback: .noConnection)
        let study = SnapshotTimerStudy.make(client: client)
        defer { try? study.reset() }
        study.setConsent(Date().addingTimeInterval(-2 * day))
        study.automaticUploads = true

        study.appendRows(1)
        #expect(study.pendingBatches.count == 1)

        for _ in 0..<10 {
            study.appendRows(1)
        }
        #expect(study.pendingBatches.count == 1)
        #expect(!study.shouldCreateSnapshot())

        // The next day the following event creates the next snapshot.
        study.markSnapshotDue()
        study.appendRows(1)
        #expect(study.pendingBatches.count == 2)
        #expect(!study.shouldCreateSnapshot())
    }

    @Test("After the study end exactly one final snapshot is created, and none after completion")
    func exactlyOneFinalSnapshotAfterEnd() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 2)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-30 * hour))
        try await study.uploadRemainingPendingFiles()
        _ = study.endStudyPeriod()

        study.automaticUploads = true
        #expect(study.shouldCreateSnapshot())
        study.uploadIfNecessary()
        #expect(await waitUntil {
            let calls = await client.callCount
            return study.pendingBatches.isEmpty && calls == 2
        })

        for _ in 0..<5 {
            study.uploadIfNecessary()
        }
        #expect(!study.shouldCreateSnapshot())
        #expect(study.pendingBatches.isEmpty)

        #expect(try await study.finishParticipation())
        study.uploadIfNecessary()
        #expect(!study.shouldCreateSnapshot())
        #expect(study.pendingBatches.isEmpty)
        #expect(await client.callCount == 2)
    }

    @Test("Early termination records the termination and stages exactly one final snapshot")
    func earlyTerminationStagesOneFinalSnapshot() async throws {
        let client = ScriptedUploadClient(fallback: .noConnection)
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 2)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-hour))
        study.automaticUploads = true
        #expect(!study.shouldCreateSnapshot())

        study.terminateParticipationImmediately()
        #expect(study.pendingBatches.count == 2)
        #expect(!study.shouldCreateSnapshot())

        // Rows after the termination are not recorded, so no further snapshot is needed.
        study.appendRows(3)
        study.uploadIfNecessary()
        #expect(study.pendingBatches.count == 2)

        let newestBatch = try #require(study.pendingBatches.last)
        let file = try #require(study.files(in: study.studyDirectory(type: .upload).appendingPathComponent(newestBatch)).first)
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        #expect(rows.count == 3)
        #expect(rows.last?["terminationReason"] as? String == "terminatedByUser")
    }

    // MARK: - Uploading pending data

    @Test("Several offline days are uploaded newest to oldest once a connection is back")
    func offlineBacklogUploadsNewestFirst() async throws {
        let client = ScriptedUploadClient(fallback: .noConnection)
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 0)
        defer { try? study.reset() }

        let now = Date()
        for dayOffset in stride(from: 3, through: 1, by: -1) {
            study.appendRows(1)
            try study.copyMainJSONToUpload(date: now.addingTimeInterval(-Double(dayOffset) * day))
        }
        study.appendRows(1)
        study.markSnapshotDue()
        #expect(study.shouldCreateSnapshot())
        try study.createSnapshot(date: now)
        #expect(study.pendingBatches.count == 4)

        // Without a connection every chance tries all four days and keeps them.
        await study.uploadPendingFiles().value
        #expect(await client.callCount == 4)
        #expect(study.pendingBatches.count == 4)

        // The connection is back: the next chance uploads every day, newest first.
        await client.setFallback(.accept)
        let offlineAttempts = await study.uploadAttempts.count
        await study.uploadPendingFiles().value

        #expect(study.pendingBatches.isEmpty)
        let attempts = await Array(study.uploadAttempts.dropFirst(offlineAttempts))
        #expect(attempts.map(\.rows) == [4, 3, 2, 1])
        #expect(attempts.map(\.batch) == attempts.map(\.batch).sorted(by: >))
    }

    @Test("After an update, pending batches are uploaded and the snapshot timer follows the old upload date")
    func upgradeWithPendingBatchesAndOnlyUploadDate() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 2)
        defer { try? study.reset() }

        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-3 * hour))
        study.store.update(Study.Keys.LastSnapshotDate, value: nil)
        study.markUploadSuccessful(newDate: Date().addingTimeInterval(-3 * hour))
        #expect(study.lastSnapshotDate == nil)
        #expect(!study.shouldCreateSnapshot())

        study.automaticUploads = true
        study.uploadIfNecessary()
        #expect(await waitUntil { study.pendingBatches.isEmpty })
        #expect(await client.callCount == 1)

        study.markUploadSuccessful(newDate: Date().addingTimeInterval(-25 * hour))
        #expect(study.shouldCreateSnapshot())
    }

    @Test("A batch that cannot be uploaded does not keep the other batches from being uploaded")
    func invalidItemsDoNotBlockValidBatches() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        let uploadDirectory = study.studyDirectory(type: .upload)
        let now = Date()

        // A batch with two files of the same name in different folders cannot be uploaded.
        let brokenBatch = try study.copyMainJSONToUpload(date: now.addingTimeInterval(-hour))
        let mainFileName = try #require(study.files(in: brokenBatch).first).lastPathComponent
        let nested = brokenBatch.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: nested.appendingPathComponent(mainFileName))

        // A folder that is not a batch and a file outside of any batch.
        try FileManager.default.createDirectory(
            at: uploadDirectory.appendingPathComponent("not-a-batch", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: uploadDirectory.appendingPathComponent("stray.json"))

        try study.copyMainJSONToUpload(date: now)
        try study.copyMainJSONToUpload(date: now.addingTimeInterval(-2 * hour))

        await #expect(throws: StudyFileError.self) {
            try await study.uploadRemainingPendingFiles()
        }

        #expect(await client.callCount == 2)
        #expect(study.pendingBatches.contains(brokenBatch.lastPathComponent))
        #expect(!study.pendingBatches.contains(StudyFileManager.uploadTimestampString(from: now)))
    }

    @Test("A file another process uploaded and deleted meanwhile counts as done")
    func fileDeletedDuringUploadIsNotAnError() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        let batch = try study.copyMainJSONToUpload()
        let file = try #require(study.files(in: batch).first)
        await client.setOnCall { try? FileManager.default.removeItem(at: file) }

        try await study.uploadRemainingPendingFiles()

        #expect(await client.callCount == 1)
        #expect(study.pendingBatches.isEmpty)
        #expect(await study.didFinishAllPendingUploadsCallCount == 1)
    }

    @Test("A file removed before its turn in the pass is skipped without an error")
    func fileDeletedBeforeUploadIsSkipped() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        study.extraSnapshotFileName = "extra.json"
        try study.createSnapshot(date: Date())
        await MainActor.run {
            study.onWillUpload = { files in
                for file in files where file.lastPathComponent == "extra.json" {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }

        try await study.uploadRemainingPendingFiles()

        #expect(await client.callCount == 1)
        #expect(study.pendingBatches.isEmpty)
    }

    @Test("Snapshots written while upload passes run are never lost and each is uploaded once", .timeLimit(.minutes(3)))
    func snapshotsDuringRunningPassesAreNeverLost() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }

        let snapshotCount = 30
        let start = Date().addingTimeInterval(-Double(snapshotCount) * hour)

        let passes = Task.detached {
            var tasks: [Task<Void, Never>] = []
            for _ in 0..<(snapshotCount * 2) {
                tasks.append(study.uploadPendingFiles())
                await Task.yield()
            }
            await awaitAll(tasks)
        }

        var failures = 0
        for index in 0..<snapshotCount {
            do {
                try study.copyMainJSONToUpload(date: start.addingTimeInterval(Double(index) * hour))
            } catch {
                failures += 1
            }
            if index % 5 == 0 {
                await Task.yield()
            }
        }

        await passes.value
        try await study.uploadRemainingPendingFiles()

        #expect(failures == 0)
        #expect(study.pendingBatches.isEmpty)
        let batches = await study.uploadAttempts.map(\.batch)
        #expect(batches.count == snapshotCount)
        #expect(Set(batches).count == snapshotCount)
    }

    @Test("The registry snapshots the active study and uploads pending data of every study")
    func registryUploadsPendingDataOfAllStudies() async throws {
        let activeClient = ScriptedUploadClient()
        let active = SnapshotTimerStudy.makeRunning(client: activeClient, rows: 2)
        defer { try? active.reset() }

        // A former study whose final snapshot failed to upload at termination.
        let formerClient = ScriptedUploadClient([.noConnection], fallback: .accept)
        let former = SnapshotTimerStudy.makeRunning(client: formerClient, rows: 1)
        defer { try? former.reset() }
        former.automaticUploads = true
        former.terminateParticipationImmediately()
        #expect(await waitUntil { await formerClient.callCount == 1 })
        #expect(former.pendingBatches.count == 1)
        #expect(!former.isActive)

        let registry = StudyRegistry(studies: [former, active])
        #expect(registry.currentActiveStudy === active)

        active.automaticUploads = true
        registry.uploadPendingData()

        #expect(await waitUntil { active.pendingBatches.isEmpty && former.pendingBatches.isEmpty })
        #expect(await activeClient.callCount == 1)
        #expect(await formerClient.callCount == 2)
        #expect(active.lastSnapshotDate != nil)
        #expect(!former.shouldCreateSnapshot())
    }

    @Test("A study can keep its emptied upload directories")
    func studyCanKeepEmptyUploadDirectories() async throws {
        let client = ScriptedUploadClient()
        let study = SnapshotTimerStudy.makeRunning(client: client, rows: 1)
        defer { try? study.reset() }
        study.keepsEmptyUploadDirectories = true

        let firstBatch = try study.copyMainJSONToUpload(date: Date().addingTimeInterval(-hour))
        await study.uploadPendingFiles().value
        #expect(FileManager.default.fileExists(atPath: firstBatch.path))

        let secondBatch = try study.copyMainJSONToUpload(date: Date())
        try await study.uploadRemainingPendingFiles()
        #expect(FileManager.default.fileExists(atPath: secondBatch.path))
        #expect(await client.callCount == 2)
        #expect(study.studyFileManager.isUploadFolderEmpty(study: study))

        // Directories are removed by default.
        study.keepsEmptyUploadDirectories = false
        try study.copyMainJSONToUpload(date: Date().addingTimeInterval(hour))
        await study.uploadPendingFiles().value
        #expect(study.pendingBatches.isEmpty)
    }
}
