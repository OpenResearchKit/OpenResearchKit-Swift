//
//  DistributionChannel.swift
//  OpenResearchKit
//

import Foundation
import HTTPTypes

/// Who a build of the app is meant for, independent of the platform and the store.
///
/// The study backend can answer differently for each channel, for example open a study to beta testers only,
/// and it can tell the data of testers apart. The app passes its channel with the connection settings: in
/// `UploadConfiguration` for the requests of its studies, and to `DefaultSignalService` for signals.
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
}
