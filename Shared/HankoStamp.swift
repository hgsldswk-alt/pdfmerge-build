import PDFKit
import UIKit

enum HankoStamp {
    enum Corner: String, CaseIterable, Sendable { case bottomRight, topRight, bottomLeft }

    static func rect(for bounds: CGRect, corner: Corner, scale: CGFloat = 0.18) -> CGRect {
        let side = min(bounds.width, bounds.height) * scale
        let margin = min(bounds.width, bounds.height) * 0.06
        switch corner {
        case .bottomRight: return CGRect(x: bounds.maxX - margin - side, y: bounds.minY + margin, width: side, height: side)
        case .topRight: return CGRect(x: bounds.maxX - margin - side, y: bounds.maxY - margin - side, width: side, height: side)
        case .bottomLeft: return CGRect(x: bounds.minX + margin, y: bounds.minY + margin, width: side, height: side)
        }
    }

    static func write(source: URL, to destination: URL, hanko: Hanko, corner: Corner, allPages: Bool) throws -> Int {
        guard let doc = PDFDocument(url: source), doc.pageCount > 0, let cg = hanko.image().cgImage else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let renderer = UIGraphicsPDFRenderer(bounds: doc.page(at: 0)?.bounds(for: .mediaBox) ?? .zero)
        var stamped = 0
        try renderer.writePDF(to: destination) { ctx in
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                let box = page.bounds(for: .mediaBox)
                ctx.beginPage(withBounds: box, pageInfo: [:])
                let g = ctx.cgContext
                g.saveGState()
                g.translateBy(x: 0, y: box.height)
                g.scaleBy(x: 1, y: -1)
                page.draw(with: .mediaBox, to: g)
                if allPages || i == 0 {
                    g.setAlpha(0.92)
                    g.draw(cg, in: rect(for: CGRect(origin: .zero, size: box.size), corner: corner))
                    stamped += 1
                }
                g.restoreGState()
            }
        }
        return stamped
    }
}
