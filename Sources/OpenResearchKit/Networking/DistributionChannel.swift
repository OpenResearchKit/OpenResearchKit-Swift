//
//  DistributionChannel.swift
//  OpenResearchKit
//

import Foundation
import HTTPTypes

/// Who a build of the app is meant for, independent of the platform and the store.
///
/// The study backend can answer differently for each channel, for example open a study to beta testers only,
/// and it can tell the data of testers apart. The app sets `current` once at launch, before the first request.
///
/// How a platform maps its builds is up to the app. On iOS: App Store → `production`, TestFlight → `beta`,
/// builds run from Xcode → `development`. On Android: the production track → `production`, the testing tracks
/// or other tester distribution → `beta`, debug builds → `development`.
public enum DistributionChannel: String, CaseIterable, Sendable {

    /// Builds the public installs from a store.
    case production
    /// Builds for testers before a release.
    case beta
    /// Builds of the developers.
    case development

    /// The header field that carries the channel on every request to the study backend.
    public static let headerFieldName = HTTPField.Name("X-Distribution-Channel")!

    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedCurrent: DistributionChannel?

    /// The channel of this app, or `nil` if the app did not set one. Requests then carry no channel,
    /// and the study backend treats them as `production` requests.
    public static var current: DistributionChannel? {
        get { lock.withLock { storedCurrent } }
        set { lock.withLock { storedCurrent = newValue } }
    }

}
