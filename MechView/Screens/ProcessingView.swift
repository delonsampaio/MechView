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
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Severity.green.color)
            }
            Text(model.statusText)
                .font(.title2.weight(.semibold))
                .accessibilityIdentifier("processing.status")
        }
    }

    private func failureCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isPartial {
                Text(model.partialMessage).font(.headline)
            }
            Text(message)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await model.retry() }
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("processing.retry")

            if model.canOpenReport {
                Button {
                    onOpenReport(model.runID)
                } label: {
                    Label("Open report", systemImage: "doc.text")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("processing.openReport")
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var stepList: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(model.steps) { step in
                HStack(spacing: 12) {
                    Image(systemName: icon(for: step.status))
                        .foregroundStyle(tint(for: step.status))
                        .frame(width: 24)
                    Text(step.title)
                        .foregroundStyle(step.status == .pending ? .secondary : .primary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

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
