//
//  Study+SurveyBanner.swift
//
//
//  Created by Lennart Fischer on 26.08.26.
//

import Foundation
import SwiftUI

/// A survey banner that is due for a study.
public enum StudySurveyBanner: Hashable {
    /// A mid-study survey is due.
    case mid(MidStudySurvey)
    /// The study has ended and the completion survey is due.
    case completion
}

extension Study {

    /// The survey banner due at `date`, or `nil` if none is due.
    ///
    /// When both are due, the completion survey takes priority over a
    /// mid-study survey. No survey is due after the conclusion survey was
    /// completed, even while a study waits for its completion acknowledgement.
    /// Use this to decide whether to show a banner (for example, before adding
    /// a `UIHostingController`) without building a view, then pass the result
    /// to ``surveyBannerView(for:)``.
    ///
    /// - Parameter date: The date to evaluate. Defaults to the study's current date.
    public func surveyBanner(at date: Date? = nil) -> StudySurveyBanner? {
        let date = date ?? dateGenerator.generate()
        if let terminationSurveyStudy = self as? (any HasTerminationSurvey) {
            if terminationSurveyStudy.hasCompletedTerminationSurvey {
                return nil
            }

            if hasConclusionSurvey, terminationSurveyStudy.shouldDisplayTerminationSurvey(at: date) {
                return .completion
            }
        }

        if let midSurveyStudy = self as? (any HasMidSurvey),
           let survey = midSurveyStudy.midStudySurveyToDisplay(at: date) {
            return .mid(survey)
        }

        return nil
    }

    /// The view for `banner`, or `nil` if this study doesn't support that kind of survey.
    public func surveyBannerView(for banner: StudySurveyBanner) -> AnyView? {
        switch banner {
        case .mid(let survey):
            return (self as? any HasMidSurvey)?.midSurveyBannerView(for: survey)
        case .completion:
            return (self as? any HasTerminationSurvey)?.terminationBannerView
        }
    }

    /// The next date after the given date at which the due survey can change without a change to the study,
    /// because a survey becomes available or expires. Returns `nil` when no such date is scheduled.
    func nextSurveyBannerChangeDate(after date: Date) -> Date? {
        var dates: [Date] = []

        if let terminationSurveyStudy = self as? (any HasTerminationSurvey) {
            guard !terminationSurveyStudy.hasCompletedTerminationSurvey else {
                return nil
            }

            if hasConclusionSurvey, let actualStudyEndDate = terminationSurveyStudy.actualStudyEndDate {
                dates.append(actualStudyEndDate)
            }
        }

        if let midSurveyStudy = self as? (any HasMidSurvey) {
            for survey in midSurveyStudy.pendingMidStudySurveys(at: date) {
                if let availabilityDate = midSurveyStudy.midStudySurveyAvailabilityDate(for: survey) {
                    dates.append(availabilityDate)
                }

                if let expirationDate = midSurveyStudy.midStudySurveyExpirationDate(for: survey) {
                    dates.append(expirationDate)
                }
            }
        }

        return dates
            .filter { $0 > date }
            .min()
    }

    /// A conclusion survey is due only if one is configured and the study is not completed yet.
    private var hasConclusionSurvey: Bool {
        !isCompleted && (self as? LongTermStudy)?.concludingSurveyURL != nil
    }

    /// Presents the survey that is due now, using the shared banner priority.
    @discardableResult
    public func showDueSurveyIfNeeded(at date: Date? = nil) -> Bool {
        switch surveyBanner(at: date) {
        case .mid(let survey):
            StudyPresenter.show(
                study: self,
                midStudySurvey: survey
            )
        case .completion:
            StudyPresenter.show(
                study: self,
                surveyType: .completion
            )
        case nil:
            return false
        }

        return true
    }

}
