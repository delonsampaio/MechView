import MechViewKit
import SwiftUI

/// The hidden Prompt Playground (SPEC section 10): edit the Gemini settings and re-run Pass 1 on a
/// finished run. Opened by a long press on the Home title.
struct PlaygroundView: View {
    @State var model: PlaygroundViewModel
    let onDone: () -> Void

    @State private var confirmsReset = false

    var body: some View {
        NavigationStack {
            Form {
                if !model.validationErrors.isEmpty {
                    Section {
                        Text("Fix the highlighted fields to save.")
                            .font(.footnote).foregroundStyle(.red)
                            .accessibilityIdentifier("playground.invalidNote")
                    }
                }
                instructionSection
                modelSection
                requestSection
                rerunSection
                if model.lastRevision != nil || model.lastCall != nil { resultSection }
                resetSection
            }
            .accessibilityIdentifier("playground.root")
            .navigationTitle("Prompt Playground")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDone() }
                        .disabled(!model.validationErrors.isEmpty)
                        .accessibilityIdentifier("playground.done")
                }
            }
            .task { await model.load() }
            .onAppear { model.screenAppeared() }
            .onDisappear {
                model.save()
                model.screenDisappeared()
            }
            .confirmationDialog("Reset all settings?", isPresented: $confirmsReset, titleVisibility: .visible) {
                Button("Reset all settings", role: .destructive) { model.resetAllSettings() }
                    .accessibilityIdentifier("playground.resetAllConfirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The system instruction, model and every request setting go back to their defaults.")
            }
        }
        .interactiveDismissDisabled(!model.validationErrors.isEmpty)
    }

    // MARK: System instruction

    private var instructionSection: some View {
        Section {
            TextEditor(text: $model.systemInstruction)
                .font(.footnote.monospaced())
                .frame(height: 200)
                .accessibilityIdentifier("playground.instruction")
            if let error = model.instructionError { errorText(error) }
            Button("Reset to default") { model.resetInstruction() }
                .accessibilityIdentifier("playground.resetInstruction")
        } header: {
            Text("System instruction")
        }
    }

    // MARK: Model

    private var modelSection: some View {
        Section("Model") {
            TextField("Model ID", text: $model.modelID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("playground.modelID")
            if let error = model.modelIDError { errorText(error) }
            Button {
                Task { await model.listModels() }
            } label: {
                HStack {
                    Text("List models")
                    if model.isListingModels { ProgressView() }
                }
            }
            .disabled(!model.canListModels)
            .accessibilityIdentifier("playground.listModels")
            if let error = model.modelListError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            ForEach(model.models, id: \.self) { id in
                Button {
                    model.selectModel(id)
                } label: {
                    HStack {
                        Text(id).font(.footnote.monospaced())
                        Spacer()
                        if id == model.modelID { Image(systemName: "checkmark") }
                    }
                }
                .foregroundStyle(.primary)
            }
        }
    }

    // MARK: Request settings

    private var requestSection: some View {
        Section("Request") {
            HStack {
                Text("Frames per second")
                Spacer()
                TextField("1.0", text: $model.fpsText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .accessibilityIdentifier("playground.fps")
                Stepper("Frames per second", onIncrement: model.incrementFPS, onDecrement: model.decrementFPS)
                    .labelsHidden()
                    .accessibilityIdentifier("playground.fpsStepper")
            }
            if let error = model.fpsError { errorText(error) }

            thinkingControl(
                "Pass 1 thinking", selection: $model.pass1Thinking, budget: $model.pass1BudgetText,
                error: model.pass1BudgetError, id: "playground.pass1Thinking")
            thinkingControl(
                "Pass 2 thinking", selection: $model.pass2Thinking, budget: $model.pass2BudgetText,
                error: model.pass2BudgetError, id: "playground.pass2Thinking")
            if let error = model.thinkingError { errorText(error) }

            Toggle("Set temperature", isOn: $model.temperatureEnabled)
                .accessibilityIdentifier("playground.temperatureToggle")
            if model.temperatureEnabled {
                TextField("0 to 2", text: $model.temperatureText)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("playground.temperature")
                if let error = model.temperatureError { errorText(error) }
            }

            Picker("Media resolution", selection: $model.mediaResolution) {
                Text("Default").tag(MediaResolution?.none)
                Text("Low").tag(MediaResolution?.some(.low))
                Text("Medium").tag(MediaResolution?.some(.medium))
                Text("High").tag(MediaResolution?.some(.high))
            }
            .accessibilityIdentifier("playground.mediaResolution")

            Stepper("Pass 2 concurrency: \(model.pass2Concurrency)", value: $model.pass2Concurrency, in: 1...6)
                .accessibilityIdentifier("playground.concurrency")
        }
    }

    @ViewBuilder
    private func thinkingControl(
        _ title: String, selection: Binding<ThinkingConfig>, budget: Binding<String>, error: String?, id: String
    ) -> some View {
        let choices = model.thinkingChoices
        if choices.usesBudget {
            HStack {
                Text("\(title) (token budget)")
                Spacer()
                // A minus sign is typed on the full keyboard (-1 means "dynamic").
                TextField("Model default", text: budget)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 120)
                    .accessibilityIdentifier(id)
            }
            if let error { errorText(error) }
        } else {
            Picker(title, selection: levelBinding(selection)) {
                // "Model default" is always offered when nothing is chosen, so the picker never has an
                // empty selection; it is a real choice only on models that allow it.
                if choices.allowsUnset || selection.wrappedValue == .unset {
                    Text("Model default").tag(ThinkingLevel?.none)
                }
                ForEach(choices.levels, id: \.self) { level in
                    Text(level.rawValue).tag(ThinkingLevel?.some(level))
                }
            }
            .accessibilityIdentifier(id)
        }
    }

    /// The picker works on an optional level; `nil` is "model default".
    private func levelBinding(_ thinking: Binding<ThinkingConfig>) -> Binding<ThinkingLevel?> {
        Binding(
            get: {
                if case .level(let level) = thinking.wrappedValue { return level }
                return nil
            },
            set: { thinking.wrappedValue = $0.map { .level($0) } ?? .unset })
    }

    private func errorText(_ message: String) -> some View {
        Text(message).font(.footnote).foregroundStyle(.red)
    }

    // MARK: Reset

    private var resetSection: some View {
        Section {
            Button("Reset all settings", role: .destructive) { confirmsReset = true }
                .accessibilityIdentifier("playground.resetAll")
        }
    }

    // MARK: Re-run

    @State private var confirmsRerun = false

    private var rerunSection: some View {
        Section {
            Picker("Run", selection: runSelection) {
                ForEach(model.runs) { run in
                    Text(run.title).tag(Optional(run.id))
                }
            }
            .disabled(model.runs.isEmpty)
            .accessibilityIdentifier("playground.runPicker")
            if model.runs.isEmpty {
                Text("No run with an uploaded video yet.").font(.footnote).foregroundStyle(.secondary)
            }
            Button {
                if model.hasEdits { confirmsRerun = true } else { model.startRerun() }
            } label: {
                HStack {
                    Text("Re-run Pass 1")
                    if model.isRerunning { ProgressView() }
                }
            }
            .disabled(!model.canRerun)
            .accessibilityIdentifier("playground.rerun")
            .confirmationDialog(
                "This report has your edits. A re-run makes a new report without them.",
                isPresented: $confirmsRerun, titleVisibility: .visible
            ) {
                Button("Re-run anyway") { model.startRerun() }
            }
            if let status = model.rerunStatus {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
            if let error = model.rerunError { errorText(error) }
        } header: {
            Text("Re-run")
        } footer: {
            Text("Saves these settings, reuses the uploaded video and starts a new revision.")
        }
    }

    private var runSelection: Binding<UUID?> {
        Binding(
            get: { model.selectedRunID },
            set: { id in
                guard let id else { return }
                Task { await model.select(run: id) }
            })
    }

    // MARK: Result

    private var resultSection: some View {
        Section {
            if let findings = model.lastFindings {
                Text("\(findings.count) finding\(findings.count == 1 ? "" : "s")")
                    .font(.headline)
                    .accessibilityIdentifier("playground.findingCount")
                if model.lastDroppedCount > 0 {
                    Text("\(model.lastDroppedCount) dropped (could not be read)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(findings) { finding in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: finding.severity.systemImage)
                                .foregroundStyle(finding.severity.color)
                            Text(finding.component).font(.subheadline.weight(.semibold))
                        }
                        Text("Measured: \(finding.measuredValue ?? "\u{2014}")").font(.footnote)
                        Text(finding.customerSummary).font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            DisclosureGroup("Last request / response") {
                VStack(alignment: .leading, spacing: 12) {
                    if let call = model.lastCall {
                        Text("\(call.method) \(call.path)").font(.footnote.monospaced().weight(.semibold))
                        Text(call.statusCode > 0
                             ? "Status \(call.statusCode) \u{00B7} \(call.durationText)"
                             : "No HTTP status \u{00B7} \(call.durationText)")
                            .font(.footnote)
                        if let errorText = call.errorText {
                            Text("This request (r\(call.revision)) failed: \(errorText)")
                                .font(.footnote).foregroundStyle(.red)
                                .accessibilityIdentifier("playground.lastCallError")
                        }
                        codeBlock("Headers", call.headers)
                        codeBlock("Request body", call.requestBody)
                    } else {
                        Text("No request was recorded for this revision.").font(.footnote).foregroundStyle(.secondary)
                    }
                    if let raw = model.lastRawResponse { codeBlock("Response", raw) }
                }
            }
            .accessibilityIdentifier("playground.lastCall")
        } header: {
            Text("Last Pass 1 result" + (model.lastRevision.map { " (r\($0))" } ?? ""))
        }
    }

    private func codeBlock(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                Text(text).font(.caption2.monospaced()).textSelection(.enabled)
            }
        }
    }
}
