import MechViewKit
import UIKit

/// Draws a shop copy on US Letter pages. Text stays selectable, so it can be copied into shop software.
enum ShopPDFRenderer {
    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 40
    private static var width: CGFloat { page.width - margin * 2 }
    private static var bottom: CGFloat { page.height - margin - 20 }
    private static let photoHeight: CGFloat = 250

    private enum Element {
        case text(NSAttributedString, space: CGFloat)
        case photo(UIImage)
        case rule

        var height: CGFloat {
            switch self {
            case .text(let text, let space):
                ceil(text.boundingRect(
                    with: CGSize(width: width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height) + space
            case .photo(let image): fitted(image).height + 8
            case .rule: 14
            }
        }
    }

    /// `photos` maps a finding's id to its picture, with the arrow or square already drawn.
    static func render(_ document: ShopDocument, photos: [String: URL]) -> Data {
        UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            var y = margin
            var number = 0

            func newPage() {
                context.beginPage()
                number += 1
                y = margin
                text("Page \(number)", 9, color: .gray).draw(
                    in: CGRect(x: margin, y: page.height - margin - 10, width: width, height: 14))
            }

            /// Keeps a block on one page when it can fit on one.
            func place(_ block: [Element]) {
                let height = block.reduce(0) { $0 + $1.height }
                if y + height > bottom, height <= bottom - margin { newPage() }
                for element in block {
                    if y + element.height > bottom { newPage() }
                    switch element {
                    case .text(let string, let space):
                        string.draw(
                            with: CGRect(x: margin, y: y + space, width: width, height: element.height),
                            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                    case .photo(let image):
                        image.draw(in: CGRect(origin: CGPoint(x: margin, y: y + 6), size: fitted(image)))
                    case .rule:
                        let line = UIBezierPath()
                        line.move(to: CGPoint(x: margin, y: y + 8))
                        line.addLine(to: CGPoint(x: margin + width, y: y + 8))
                        UIColor.lightGray.setStroke()
                        line.stroke()
                    }
                    y += element.height
                }
            }

            newPage()
            place([.text(text("Inspection report", 20, bold: true), space: 0),
                   .text(text(document.disclaimer, 10, color: .darkGray), space: 2)])
            place(document.headerLines.map { .text(text($0, 11), space: 2) })
            if !document.vehicleLines.isEmpty {
                place([.rule] + document.vehicleLines.map { .text(text($0, 13, bold: true), space: 2) })
            }
            for section in document.sections {
                for (index, item) in section.items.enumerated() {
                    var block: [Element] = []
                    // The section's name travels with its first item.
                    if index == 0 { block += [.rule, heading(section.severity)] }
                    block.append(.text(text(item.title, 13, bold: true), space: 10))
                    block += item.lines.map { .text(text($0, 11), space: 3) }
                    if let url = photos[item.id], let image = shrunk(url) { block.append(.photo(image)) }
                    place(block)
                }
            }
            if !document.goodLines.isEmpty {
                place([.rule, heading(.green)] + document.goodLines.map { .text(text($0, 11), space: 3) })
            }
            if !document.recallLines.isEmpty {
                place([.rule, .text(text("RECALLS", 12, bold: true), space: 4)]
                    + document.recallLines.map { .text(text($0, 11), space: 3) })
            }
        }
    }

    private static func heading(_ severity: Severity) -> Element {
        let name = severity.label.uppercased()
        let color: UIColor = switch severity {
        case .red: UIColor(red: 0.75, green: 0.1, blue: 0.1, alpha: 1)
        case .yellow: UIColor(red: 0.6, green: 0.4, blue: 0, alpha: 1)
        case .green: UIColor(red: 0.1, green: 0.45, blue: 0.15, alpha: 1)
        }
        return .text(text(name, 12, bold: true, color: color), space: 4)
    }

    private static func text(
        _ string: String, _ size: CGFloat, bold: Bool = false, color: UIColor = .black
    ) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
            .foregroundColor: color,
        ])
    }

    private static func fitted(_ image: UIImage) -> CGSize {
        let scale = min(width / image.size.width, photoHeight / image.size.height, 1)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    /// Twice the printed size is plenty; a JPEG keeps the file small enough to text.
    private static func shrunk(_ url: URL) -> UIImage? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let size = fitted(image)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: 0.7).flatMap { UIImage(data: $0, scale: 2) }
    }
}
