import MechViewKit
import SwiftUI

/// The sheet for correcting one finding. Nothing is written until Save, Remove or Reset.
struct EditFindingView: View {
    @State var model: EditFindingViewModel
    let onClose: () -> Void
    @State private var confirmsReset = false

    var body: some View {
        NavigationStack {
            Form {
                if let error = model.errorMessage {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("edit.error")
                }
                Section("Part") {
                    TextField("Part name", text: $model.component)
                        .accessibilityIdentifier("edit.component")
                }
                Section("Severity") {
                    Picker("Severity", selection: $model.severity) {
                        ForEach(Severity.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("edit.severity")
                }
                Section("Summary for the customer") {
                    TextField("Summary", text: $model.summary, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("edit.summary")
                }
                Section("Measured value") {
                    TextField("None", text: $model.measuredValue)
                        .accessibilityIdentifier("edit.measured")
                }
                if let url = model.imageURL {
                    Section("Photo") {
                        AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                            .frame(maxWidth: .infinity, maxHeight: 220)
                    }
                }
                Section {
                    Button("Remove finding", role: .destructive) { run(model.remove) }
                        .accessibilityIdentifier("edit.remove")
                    if model.isEdited {
                        Button("Reset to original") { confirmsReset = true }
                            .accessibilityIdentifier("edit.reset")
                            .confirmationDialog(
                                "Replace your changes with the original text?", isPresented: $confirmsReset,
                                titleVisibility: .visible
                            ) {
                                Button("Reset", role: .destructive) { run(model.resetToOriginal) }
                            }
                    }
                }
                // One write at a time.
                .disabled(model.isSaving)
            }
            .navigationTitle("Edit finding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onClose).accessibilityIdentifier("edit.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { run(model.save) }
                        .disabled(!model.canSave)
                        .accessibilityIdentifier("edit.save")
                }
            }
        }
        .interactiveDismissDisabled(model.isDirty)
    }

    /// Closes only when the change was written.
    private func run(_ action: @escaping @MainActor () async -> Bool) {
        Task { if await action() { onClose() } }
    }
}
