import MechViewKit
import UIKit

/// Draws a shop copy on US Letter pages. Text stays selectable, so it can be copied into shop software.
enum ShopPDFRenderer {
    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 40
    private static var width: CGFloat { page.width - margin * 2 }
    private static var bottom: CGFloat { page.height - margin - 20 }
    private static let photoHeight: CGFloat = 250

    private static let rightWidth: CGFloat = 180
    private static var leftWidth: CGFloat { width - rightWidth - 16 }

    private enum Element {
        case text(NSAttributedString, space: CGFloat)
        case columns([NSAttributedString], [NSAttributedString])
        case photo(UIImage)
        case rule

        var height: CGFloat {
            switch self {
            case .text(let text, let space): measured(text, width) + space
            case .columns(let left, let right):
                max(column(left, leftWidth), column(right, rightWidth)) + 4
            case .photo(let image): fitted(image).height + 8
            case .rule: 14
            }
        }
    }

    private static func measured(_ text: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    }

    private static func column(_ lines: [NSAttributedString], _ width: CGFloat) -> CGFloat {
        lines.reduce(0) { $0 + measured($1, width) + 2 }
    }

    private static func draw(_ lines: [NSAttributedString], x: CGFloat, y: CGFloat, width: CGFloat) {
        var y = y
        for line in lines {
            let height = measured(line, width)
            line.draw(
                with: CGRect(x: x, y: y, width: width, height: height),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            y += height + 2
        }
    }

    /// `photos` maps a finding's id to its picture, with the arrow or square already drawn.
    static func render(_ document: ShopDocument, photos: [String: URL]) -> Data {
        var images: [String: UIImage] = [:]
        for (id, url) in photos {
            // The dashboard is evidence, not a finding: it prints smaller.
            images[id] = shrunk(url, maxHeight: id == ShopDocument.odometerPhotoID ? 160 : photoHeight)
        }
        // Drawn twice: the first pass only counts the pages for "Page 1 of 2".
        let first = draw(document, photos: images, total: 0)
        return draw(document, photos: images, total: first.pages).data
    }

    private static func draw(
        _ document: ShopDocument, photos: [String: UIImage], total: Int
    ) -> (data: Data, pages: Int) {
        var number = 0
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            var y = margin

            func newPage() {
                context.beginPage()
                number += 1
                y = margin
                let footerY = page.height - margin - 10
                text(document.footer, 9, color: .darkGray).draw(
                    in: CGRect(x: margin, y: footerY, width: width - 80, height: 14))
                text("Page \(number) of \(max(total, number))", 9, color: .darkGray).draw(
                    in: CGRect(x: page.width - margin - 70, y: footerY, width: 70, height: 14))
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
                    case .columns(let left, let right):
                        Self.draw(left, x: margin, y: y, width: leftWidth)
                        Self.draw(right, x: page.width - margin - rightWidth, y: y, width: rightWidth)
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
            let left = [text("Inspection report", 20, bold: true), text(document.disclaimer, 9, color: .darkGray)]
                + document.vehicleLines.map { line in
                    line.hasPrefix("VIN: ") ? vinText(line) : text(line, 12, bold: true)
                }
            let right = (document.repairOrderLine.map { [text($0, 14, bold: true)] } ?? [])
                + document.headerLines.map { text($0, 10) }
            place([.columns(left, right)])
            if let dashboard = photos[ShopDocument.odometerPhotoID] {
                place([.text(text("Dashboard, from the walkaround video", 9, color: .darkGray), space: 6),
                       .photo(dashboard)])
            }
            for section in document.sections {
                for (index, item) in section.items.enumerated() {
                    var block: [Element] = []
                    // A line between the urgency groups; each title names its own urgency.
                    if index == 0 { block.append(.rule) }
                    block.append(.text(text(item.title, 13, bold: true, color: color(section.severity)), space: 6))
                    if let spoken = item.spoken { block.append(.text(text(spoken, 12, bold: true), space: 3)) }
                    block += item.lines.map { .text(text($0, 10, color: .darkGray), space: 3) }
                    if let image = photos[item.id] { block.append(.photo(image)) }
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
        return (data, number)
    }

    /// Fixed-width so 0/O and 1/I stay apart, the last 8 bold for parts lookup. No spaces: it gets copied.
    private static func vinText(_ line: String) -> NSAttributedString {
        let string = NSMutableAttributedString(string: line, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: UIColor.black,
        ])
        let tail = min(8, line.utf16.count)
        string.addAttribute(
            .font, value: UIFont.monospacedSystemFont(ofSize: 12, weight: .heavy),
            range: NSRange(location: line.utf16.count - tail, length: tail))
        return string
    }

    private static func heading(_ severity: Severity) -> Element {
        .text(text(severity.label.uppercased(), 12, bold: true, color: color(severity)), space: 4)
    }

    private static func color(_ severity: Severity) -> UIColor {
        switch severity {
        case .red: UIColor(red: 0.75, green: 0.1, blue: 0.1, alpha: 1)
        case .yellow: UIColor(red: 0.6, green: 0.4, blue: 0, alpha: 1)
        case .green: UIColor(red: 0.1, green: 0.45, blue: 0.15, alpha: 1)
        }
    }

    private static func text(
        _ string: String, _ size: CGFloat, bold: Bool = false, color: UIColor = .black
    ) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
            .foregroundColor: color,
        ])
    }

    private static func fitted(_ image: UIImage, maxHeight: CGFloat = photoHeight) -> CGSize {
        let scale = min(width / image.size.width, maxHeight / image.size.height, 1)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    /// Twice the printed size is plenty; a JPEG keeps the file small enough to text.
    private static func shrunk(_ url: URL, maxHeight: CGFloat) -> UIImage? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let size = fitted(image, maxHeight: maxHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: 0.7).flatMap { UIImage(data: $0, scale: 2) }
    }
}
