import SwiftUI
import UIKit

extension PhotoViewerModel: Identifiable {}

/// The report's photos full screen: swipe between findings, zoom, and switch the arrow off.
struct PhotoViewer: View {
    @Bindable var model: PhotoViewerModel
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $model.selection) {
                ForEach(model.items) { card in
                    PhotoPage(model: model, card: card).tag(card.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) { bottomBar }
        .environment(\.colorScheme, .dark)
        .task(id: model.selection) { await model.loadSharp() }
    }

    private var topBar: some View {
        ZStack {
            Text(model.counter)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .accessibilityIdentifier("viewer.counter")
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Close photo")
                .accessibilityIdentifier("viewer.close")
                Spacer()
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var bottomBar: some View {
        if let card = model.current {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.component)
                        .font(.headline)
                        .accessibilityIdentifier("viewer.component")
                    Label(card.severity.label, systemImage: card.severity.systemImage)
                        .font(.subheadline)
                }
                Spacer(minLength: 8)
                if model.canToggleArrow(card) {
                    Button("Arrow: \(model.arrowOn ? "On" : "Off")") { model.arrowOn.toggle() }
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .accessibilityLabel("Arrow")
                        .accessibilityValue(model.arrowOn ? "On" : "Off")
                        .accessibilityIdentifier("viewer.arrow")
                }
            }
            .foregroundStyle(.white)
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
        }
    }
}

private struct PhotoPage: View {
    let model: PhotoViewerModel
    let card: ReportCard
    @State private var stored: UIImage?
    @State private var sharp: UIImage?

    var body: some View {
        let url = model.storedURL(for: card)
        let data = model.sharpData(for: card.id)
        ZoomableImage(image: sharp ?? stored)
            .accessibilityLabel("Photo of \(card.component)")
            .task(id: url) {
                if let url { stored = await Self.decode(contentsOf: url) }
            }
            .task(id: data) {
                if let data { sharp = await Self.decode(data) } else { sharp = nil }
            }
    }

    @concurrent
    private static func decode(contentsOf url: URL) async -> UIImage? {
        UIImage(contentsOfFile: url.path)?.preparingForDisplay()
    }

    @concurrent
    private static func decode(_ data: Data) async -> UIImage? {
        UIImage(data: data)?.preparingForDisplay()
    }
}
