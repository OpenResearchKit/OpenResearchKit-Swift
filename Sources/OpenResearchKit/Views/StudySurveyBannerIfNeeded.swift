//
//  StudySurveyBannerIfNeeded.swift
//
//
//  Created by Lennart Fischer on 26.08.26.
//

import SwiftUI

public struct StudySurveyBannerIfNeeded<Content: View>: View {

    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject private var study: Study

    private let content: (AnyView) -> Content

    @State private var evaluationDate: Date

    public init(
        study: Study,
        @ViewBuilder content: @escaping (AnyView) -> Content
    ) {
        self.study = study
        self.content = content
        self._evaluationDate = State(
            initialValue: study.dateGenerator.generate()
        )
    }

    public var body: some View {
        ZStack {
            if let banner = study.surveyBanner(at: evaluationDate),
               let bannerView = study.surveyBannerView(for: banner) {
                content(bannerView)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: study.studyIdentifier) { _ in
            refresh()
        }
        .onChange(of: scenePhase) { newScenePhase in
            guard newScenePhase == .active else {
                return
            }

            refresh()
        }
    }

    private func refresh() {
        evaluationDate = study.dateGenerator.generate()
    }

}

#if DEBUG

#Preview("Mid-study survey") {
    StudySurveyBannerIfNeeded(
        study: makeSurveyBannerPreviewStudy(showing: .mid)
    ) { $0 }
    .padding()
}

#Preview("Completion survey") {
    StudySurveyBannerIfNeeded(
        study: makeSurveyBannerPreviewStudy(showing: .completion)
    ) { $0 }
    .padding()
}

private func makeSurveyBannerPreviewStudy(
    showing surveyType: SurveyType
) -> LongTermWithMidSurveyStudy {
    let study = LongTermWithMidSurveyStudy(
        studyIdentifier: "StudySurveyBannerIfNeededPreview-\(surveyType)-\(UUID().uuidString)",
        studyInformation: StudyInformation(
            title: "Example Research Project",
            subtitle: "Help us understand how intentional app use changes over time.",
            contactEmail: "research@example.com",
            image: nil
        ),
        uploadConfiguration: UploadConfiguration(
            serverURL: URL(string: "https://example.com/upload")!,
            uploadFrequency: 86_400,
            apiKey: "preview"
        ),
        duration: surveyType == .completion ? 10 : 100,
        introductorySurveyURL: URL(string: "https://example.com/intro")!,
        midStudySurveys: [
            MidStudySurvey(
                id: "preview-mid-survey",
                showAfter: 10,
                url: URL(string: "https://example.com/mid")!
            )
        ],
        concludingSurveyURL: URL(string: "https://example.com/completion")!
    )

    study.store.update(
        Study.Keys.UserConsentDate,
        value: Date().addingTimeInterval(-20)
    )

    return study
}

#endif
