import UIKit

struct Hanko: Codable, Equatable, Sendable {
    enum Shape: String, Codable, CaseIterable, Sendable { case round, square, date }

    var shape: Shape = .round
    var text = ""
    var company = ""
    var colorHex = "D0312D"
    var date = Date()

    static let side: CGFloat = 300

    static func columns(_ text: String) -> [String] {
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: ""))
        guard !chars.isEmpty else { return [] }
        if chars.count <= 4 { return [String(chars)] }
        let half = (chars.count + 1) / 2
        return [String(chars[..<half]), String(chars[half...])]
    }

    static func dateLine(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%02d.%02d.%02d", (c.year ?? 0) % 100, c.month ?? 0, c.day ?? 0)
    }

    var color: UIColor {
        let v = UInt32(colorHex, radix: 16) ?? 0xD0312D
        return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    func image() -> UIImage {
        let s = Self.side
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { ctx in
            let g = ctx.cgContext
            color.setStroke()
            color.setFill()
            let rect = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: 12, dy: 12)
            switch shape {
            case .round:
                g.setLineWidth(14); g.strokeEllipse(in: rect)
                drawColumns(in: rect.insetBy(dx: 40, dy: 40))
            case .square:
                g.setLineWidth(16); g.stroke(rect)
                drawColumns(in: rect.insetBy(dx: 28, dy: 28))
            case .date:
                g.setLineWidth(10); g.strokeEllipse(in: rect)
                let band = rect.height / 3
                g.setLineWidth(6)
                for y in [rect.minY + band, rect.minY + 2 * band] {
                    let dx = sqrt(max(0, pow(rect.width / 2, 2) - pow(y - rect.midY, 2)))
                    g.move(to: CGPoint(x: rect.midX - dx, y: y)); g.addLine(to: CGPoint(x: rect.midX + dx, y: y)); g.strokePath()
                }
                centered(company.isEmpty ? " " : company, in: CGRect(x: rect.minX + 30, y: rect.minY + 20, width: rect.width - 60, height: band - 24), size: 44)
                centered(Self.dateLine(date), in: CGRect(x: rect.minX + 6, y: rect.minY + band + 8, width: rect.width - 12, height: band - 16), size: 52)
                centered(text.isEmpty ? " " : text, in: CGRect(x: rect.minX + 30, y: rect.minY + 2 * band + 4, width: rect.width - 60, height: band - 24), size: 50)
            }
        }
    }

    private func drawColumns(in box: CGRect) {
        let cols = Self.columns(text)
        guard !cols.isEmpty else { return }
        let width = box.width / CGFloat(cols.count)
        for (i, col) in cols.enumerated() {
            let chars = Array(col)
            let cell = min(width, box.height / CGFloat(chars.count))
            let x = box.maxX - width * CGFloat(i + 1)
            let top = box.midY - cell * CGFloat(chars.count) / 2
            for (j, ch) in chars.enumerated() {
                centered(String(ch), in: CGRect(x: x, y: top + cell * CGFloat(j), width: width, height: cell), size: cell * 0.86)
            }
        }
    }

    private func centered(_ s: String, in r: CGRect, size: CGFloat) {
        var font = UIFont(name: "HiraMinProN-W6", size: size) ?? .systemFont(ofSize: size, weight: .bold)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        var sz = (s as NSString).size(withAttributes: attrs)
        if sz.width > r.width, sz.width > 0 {
            font = font.withSize(size * r.width / sz.width)
            attrs[.font] = font
            sz = (s as NSString).size(withAttributes: attrs)
        }
        (s as NSString).draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: attrs)
    }
}
