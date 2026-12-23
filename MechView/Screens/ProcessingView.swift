import MechViewKit
import SwiftUI

struct ProcessingView: View {
    @State var model: RunViewModel
    /// Called once when the run has rendered. The root swaps this screen for the report.
    let onFinished: (UUID) -> Void
    /// Opens the report of a partly failed run.
    let onOpenReport: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let hint = model.keepOpenHint {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("processing.keepOpenHint")
                }
                if let message = model.failureMessage {
                    failureCard(message)
                }
                stepList
                if let loadError = model.loadError {
                    Text(loadError).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // At the bottom, where a thumb reaches.
        .safeAreaInset(edge: .bottom) { recoveryButtons }
        .navigationTitle("Inspection")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.observe() }
        .onAppear { model.screenAppeared() }
        .onDisappear { model.screenDisappeared() }
        .onChange(of: model.isFinished, initial: true) { _, finished in
            if finished { onFinished(model.runID) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            switch model.headerState {
            case .working:
                ProgressView()
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Severity.red.color)
            case .partial:
                // A report exists: a quiet notice, not an error.
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Severity.yellow.color)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Severity.green.color)
            }
            Text(model.statusText)
                .font(.title2.weight(.semibold))
                .accessibilityIdentifier("processing.status")
        }
    }

    private func failureCard(_ message: String) -> some View {
        // With a report on hand the header already says so; the body is the one next step (the run's own
        // failure text, with its technical detail, stays in the Playground).
        Text(model.isPartial ? model.partialMessage : message)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// Reading a report that exists matters more than trying again.
    @ViewBuilder
    private var recoveryButtons: some View {
        if model.failureMessage != nil {
            VStack(spacing: 10) {
                if model.canOpenReport {
                    Button { onOpenReport(model.runID) } label: { buttonLabel("Open report", "doc.text") }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("processing.openReport")
                    retryButton.buttonStyle(.bordered)
                } else {
                    retryButton.buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    private var retryButton: some View {
        Button { Task { await model.retry() } } label: { buttonLabel("Try again", "arrow.clockwise") }
            .accessibilityIdentifier("processing.retry")
    }

    private func buttonLabel(_ title: String, _ image: String) -> some View {
        Label(title, systemImage: image).font(.headline).frame(maxWidth: .infinity, minHeight: 40)
    }

    private var stepList: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(model.steps) { step in
                HStack(spacing: 12) {
                    Image(systemName: warns(step.status) ? "exclamationmark.circle.fill" : icon(for: step.status))
                        .foregroundStyle(warns(step.status) ? Severity.yellow.color : tint(for: step.status))
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text(step.title)
                        .foregroundStyle(step.status == .pending ? .secondary : .primary)
                }
                // "Upload, done": the icon alone says this on screen, so VoiceOver gets it as a value.
                .accessibilityElement(children: .combine)
                .accessibilityValue(step.accessibilityStatus)
            }
        }
    }

    private func warns(_ status: ProgressStep.Status) -> Bool { status == .failed && model.isPartial }

    private func icon(for status: ProgressStep.Status) -> String {
        switch status {
        case .done: "checkmark.circle.fill"
        case .current: "circle.dotted"
        case .pending: "circle"
        case .failed: "xmark.circle.fill"
        }
    }

    private func tint(for status: ProgressStep.Status) -> Color {
        switch status {
        case .done: Severity.green.color
        case .current: .accentColor
        case .pending: .secondary
        case .failed: Severity.red.color
        }
    }
}
