import MechViewKit
import SwiftUI
import UIKit

/// The sheet for correcting one finding. Nothing is written until Save, Remove or Reset.
struct EditFindingView: View {
    @State var model: EditFindingViewModel
    let onClose: () -> Void
    @State private var confirmsReset = false
    @State private var confirmsDiscard = false
    @State private var adjuster: SquareAdjusterModel?
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            Form {
                if let error = model.errorMessage {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("edit.error")
                }
                reference
                Section("Part") {
                    TextField("Part name", text: $model.component)
                        .focused($typing)
                        .accessibilityIdentifier("edit.component")
                }
                Section("Measurement (optional)") {
                    TextField("e.g. 2 mm, 4/32 in, 12.4 V", text: $model.measuredValue)
                        .focused($typing)
                        .accessibilityIdentifier("edit.measured")
                }
                Section("Severity") { severityButtons }
                Section("Summary for the customer") {
                    TextField("Summary", text: $model.summary, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($typing)
                        .accessibilityIdentifier("edit.summary")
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
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit finding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if model.isDirty { confirmsDiscard = true } else { onClose() }
                    }
                    .accessibilityIdentifier("edit.cancel")
                    .confirmationDialog(
                        "Discard your changes?", isPresented: $confirmsDiscard, titleVisibility: .visible
                    ) {
                        Button("Discard changes", role: .destructive, action: onClose)
                    }
                }
                // Closes the keyboard. Not on the keyboard's own bar, which lands on top of Save changes.
                if typing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { typing = false }.accessibilityIdentifier("edit.done")
                    }
                }
            }
            // At the bottom, where a thumb reaches.
            .safeAreaInset(edge: .bottom) {
                Button { run(model.save) } label: {
                    Text("Save changes").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSave || !model.isDirty)
                .accessibilityIdentifier("edit.save")
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled(model.isDirty)
        .fullScreenCover(item: $adjuster) { adjusting in
            SquareAdjusterView(
                model: adjusting, onCancel: { adjuster = nil },
                onDone: { await model.apply(adjusting); adjuster = nil })
        }
        .onChange(of: model.severity) { Task { await model.refreshPreview() } }
    }

    /// The photo and the mechanic's words, to check the text against.
    private var reference: some View {
        Section {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                if let image = model.previewImage {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: 90, height: 140)
                        .accessibilityLabel("Photo as it will look")
                } else if let url = model.imageURL {
                    AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                        .frame(width: 90, height: 140)
                        .accessibilityLabel("Photo of this finding")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your words").font(.caption).foregroundStyle(.secondary)
                    Text(model.transcript).font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("edit.words")
            }
            if model.imageURL != nil {
                Button("Move square or change frame", systemImage: "crop") { adjuster = model.makeAdjuster() }
                    .frame(minHeight: 44)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("edit.adjust")
            }
        }
    }

    private var severityButtons: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(Severity.allCases, id: \.self) { severity in
                let chosen = model.severity == severity
                Button { model.severity = severity } label: {
                    VStack(spacing: 4) {
                        Image(systemName: severity.systemImage)
                        Text(severity.label).font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .foregroundStyle(chosen ? AnyShapeStyle(severity.onColor) : AnyShapeStyle(.primary))
                    .background(
                        chosen ? AnyShapeStyle(severity.color) : AnyShapeStyle(Color(.tertiarySystemFill)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                // Borderless styles keep each button its own tap target inside a Form row.
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("edit.severity.\(severity.rawValue)")
            }
        }
        .sensoryFeedback(.selection, trigger: model.severity)
    }

    /// Closes only when the change was written.
    private func run(_ action: @escaping @MainActor () async -> Bool) {
        Task { if await action() { onClose() } }
    }
}
