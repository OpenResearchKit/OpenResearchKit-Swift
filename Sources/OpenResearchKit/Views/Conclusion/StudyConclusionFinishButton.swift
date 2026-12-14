//
//  StudyConclusionFinishButton.swift
//  OpenResearchKit
//

import SwiftUI

/// Sends the final study data and completes a study that waits for its acknowledgement,
/// using the system's prominent button style.
public struct StudyConclusionFinishButton: View {

    private enum FinishState {
        case idle
        case finishing
        case failed(any Error)
    }

    @ObservedObject private var study: LongTermStudy
    private let onFinish: () -> Void

    @State private var finishState: FinishState = .idle

    /// - Parameter onFinish: Called after the study is completed.
    public init(study: LongTermStudy, onFinish: @escaping () -> Void = {}) {
        self.study = study
        self.onFinish = onFinish
    }

    private var isFinishing: Bool {
        if case .finishing = finishState { true } else { false }
    }

    private var isShowingUploadFailure: Binding<Bool> {
        Binding(
            get: { if case .failed = finishState { true } else { false } },
            set: { if !$0, case .failed = finishState { finishState = .idle } }
        )
    }

    public var body: some View {
        Button {
            finish()
        } label: {
            Text("Finish participation", bundle: .module)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .opacity(isFinishing ? 0 : 1)
                .overlay {
                    if isFinishing {
                        ProgressView()
                    }
                }
        }
        .prominentStudyActionStyle()
        .disabled(!study.isAwaitingCompletionAcknowledgement || isFinishing)
        .accessibilityIdentifier("finishParticipation")
        .alert(Text("Your study data could not be sent", bundle: .module), isPresented: isShowingUploadFailure) {
        } message: {
            Text("Check your internet connection and try again.", bundle: .module)
        }
    }

    /// The study only completes once its final data is sent. After a failure the participant can tap again.
    private func finish() {
        guard case .idle = finishState else {
            return
        }

        finishState = .finishing

        Task { @MainActor in
            do {
                let completed = try await study.finishParticipation()
                finishState = .idle
                if completed {
                    onFinish()
                }
            } catch {
                finishState = .failed(error)
            }
        }
    }

}

extension View {

    @ViewBuilder
    internal func prominentStudyActionStyle() -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glassProminent).controlSize(.large)
        } else {
            self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    /// Places `bar` at the bottom safe area, with a soft scroll edge on systems that support it.
    @ViewBuilder
    public func studyBottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            self
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .safeAreaBar(edge: .bottom) { bar().padding(.horizontal, 24).padding(.bottom, 8) }
        } else {
            self.safeAreaInset(edge: .bottom, spacing: 0) {
                bar().padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: .infinity).background(.bar)
            }
        }
    }

}
