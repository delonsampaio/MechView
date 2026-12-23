import MechViewKit
import SwiftUI
import UIKit

/// Full screen: drag the square, resize it by a corner, or pick a clearer frame.
struct SquareAdjusterView: View {
    let model: SquareAdjusterModel
    let onCancel: () -> Void
    let onDone: () async -> Void
    /// Done is being carried out: no second tap, no late Cancel or pick.
    @State private var isApplying = false

    /// How far from a corner a finger still grabs it.
    private static let reach: CGFloat = 22
    @State private var fitted = CGSize.zero
    @State private var drag: (start: CGPoint, handle: SquareHandle, box: [Int])?
    @State private var strip = ScrollPosition()

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("Cancel", action: onCancel).accessibilityIdentifier("adjust.cancel")
                Spacer()
                Button("Done") {
                    isApplying = true
                    Task { await onDone() }
                }
                    .fontWeight(.semibold)
                    // Not while a frame is still being read: the square would go on the wrong one.
                    .disabled(model.isLoadingFrame)
                    .accessibilityIdentifier("adjust.done")
            }
            .font(.body)
            .frame(minHeight: 44)
            .padding(.horizontal, 20)
            // Above the photo, whose grab area reaches past its edges.
            .zIndex(1)

            photo
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let error = model.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.yellow)
            }
            if !model.times.isEmpty { frameStrip }

            Group {
                if model.box == nil {
                    Button("Add square", systemImage: "plus.square", action: model.addSquare)
                        .accessibilityIdentifier("adjust.add")
                } else {
                    Button("Remove square", systemImage: "minus.square", action: model.removeSquare)
                        .accessibilityIdentifier("adjust.remove")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.bottom, 8)
            // Never place a square on a picture that isn't there.
            .disabled(model.image == nil)
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .disabled(isApplying)
        .task { await model.load() }
    }

    @ViewBuilder
    private var photo: some View {
        if let image = model.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { fitted = $0 }
                .overlay { square }
                .accessibilityElement()
                .accessibilityLabel("Photo with its square")
                .accessibilityIdentifier("adjust.photo")
        } else if model.isPhotoMissing {
            Text(model.times.isEmpty ? "This photo is unavailable." : "This photo is unavailable. Pick a frame below.")
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        } else {
            ProgressView()
        }
    }

    private var square: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let box = model.box {
                let rect = SquareGeometry.viewRect(box, fitted: fitted)
                Rectangle()
                    .strokeBorder(.white, lineWidth: 2)
                    .background(Rectangle().stroke(.black.opacity(0.6), lineWidth: 4))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                ForEach(Array(corners(of: rect).enumerated()), id: \.offset) { _, corner in
                    Circle()
                        .fill(.white)
                        .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1))
                        .frame(width: 18, height: 18)
                        .offset(x: corner.x - 9, y: corner.y - 9)
                }
            }
        }
        // Corners on the photo's edge stay grabbable from just outside it.
        .contentShape(Rectangle().inset(by: -Self.reach))
        .coordinateSpace(.named("photo"))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("photo"))
                .onChanged(moved)
                .onEnded { _ in drag = nil })
    }

    private func corners(of rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ]
    }

    private func moved(_ value: DragGesture.Value) {
        // What was grabbed is decided where the finger landed, against the square as it was then.
        if drag?.start != value.startLocation {
            guard let box = model.box,
                  let handle = SquareGeometry.handle(
                    at: value.startLocation, square: SquareGeometry.viewRect(box, fitted: fitted), reach: Self.reach)
            else {
                drag = nil
                return
            }
            drag = (value.startLocation, handle, box)
        }
        guard let drag else { return }
        let by = SquareGeometry.normalized(value.translation, fitted: fitted)
        model.setBox(SquareGeometry.dragged(drag.box, drag.handle, dx: by.dx, dy: by.dy))
    }

    private var frameStrip: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 6) {
                ForEach(model.times, id: \.self) { time in
                    Button { Task { await model.select(time) } } label: {
                        thumbnail(time)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(format: "Frame at %.2f seconds", time))
                    .accessibilityAddTraits(time == model.selectedTime ? .isSelected : [])
                    .task { await model.loadThumbnail(time) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
        }
        .scrollPosition($strip)
        .frame(height: 84)
        .accessibilityIdentifier("adjust.strip")
        .onAppear { strip.scrollTo(id: model.selectedTime, anchor: .center) }
    }

    private func thumbnail(_ time: Double) -> some View {
        Group {
            if let data = model.thumbnails[time], let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.15)
            }
        }
        .frame(width: 56, height: 80)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            if time == model.selectedTime {
                RoundedRectangle(cornerRadius: 6).strokeBorder(.yellow, lineWidth: 3)
            }
        }
    }
}
