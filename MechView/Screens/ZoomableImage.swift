import AVFoundation
import SwiftUI
import UIKit

/// A picture that pinches, double-taps and pans (UIScrollView, so it cooperates with a paging view).
/// Swapping in another picture of the same shape (the full-size frame) keeps zoom and position.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage?

    func makeUIView(context: Context) -> ZoomScrollView { ZoomScrollView() }

    func updateUIView(_ view: ZoomScrollView, context: Context) { view.show(image) }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private static let maximumZoom: CGFloat = 6
    private static let doubleTapZoom: CGFloat = 3

    private let imageView = UIImageView()
    private var fittedBounds = CGSize.zero
    private var fittedAspect: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = Self.maximumZoom
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ image: UIImage?) {
        imageView.image = image
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = imageView.image?.size, size.width > 0, size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return }
        let aspect = size.width / size.height
        // Refit only for a new page size or a differently shaped picture, never for a sharper one.
        if bounds.size != fittedBounds || abs(aspect - fittedAspect) > 0.01 {
            fittedBounds = bounds.size
            fittedAspect = aspect
            zoomScale = 1
            let fitted = AVMakeRect(aspectRatio: size, insideRect: CGRect(origin: .zero, size: bounds.size)).size
            imageView.frame = CGRect(origin: .zero, size: fitted)
            contentSize = fitted
        }
        center()
    }

    /// Keeps a picture smaller than the page in the middle of it.
    private func center() {
        imageView.center = CGPoint(
            x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        guard zoomScale <= 1 else { return setZoomScale(1, animated: true) }
        let point = tap.location(in: imageView)
        let size = CGSize(width: bounds.width / Self.doubleTapZoom, height: bounds.height / Self.doubleTapZoom)
        zoom(to: CGRect(
            x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
            animated: true)
    }
}
