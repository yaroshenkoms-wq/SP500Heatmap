import SwiftUI
import UniformTypeIdentifiers

/// Файл для «Поделиться» (CSV или PDF).
struct TaxExportFile: Transferable {
    let name: String
    let data: Data
    let ext: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            let safe = item.name.replacingOccurrences(of: "/", with: "-")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe + "." + item.ext)
            try item.data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Годовая сводка для декларации: CSV и PDF.
enum TaxExport {
    private static func num(_ v: Double) -> String { String(format: "%.2f", v) }

    private static func q(_ s: String) -> String {
        s.contains(",") || s.contains("\"") || s.contains("\n") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    /// Строки сводки (подпись, значение) — общие для CSV и PDF.
    static func summaryLines(_ r: TaxReport) -> [(String, String)] {
        let x = r.result
        var l: [(String, String)] = [
            (tx("tax.csv.portfolio"), r.name),
            (tx("tax.csv.country"), taxCountryName(r.code)),
            (tx("tax.year"), "\(r.yearLabel) (\(r.from) – \(r.to))"),
            (tx("tax.csv.currency"), r.currency),
            (tx("tax.gainsTotal"), num(x.gains)),
            (tx("tax.lossesTotal"), num(-x.losses)),
            (tx("tax.realized"), num(x.net)),
        ]
        if r.country != nil {
            l.append((tx("tax.taxableGains"), num(x.taxableGains)))
            l.append((tx("tax.estTax"), num(x.gainsTax)))
        }
        l.append((tx("tax.divGross"), num(x.divGross)))
        l.append((tx("tax.divWithheld"), num(x.divWithheld)))
        if r.country != nil {
            l.append((tx("tax.divTax"), num(x.divTax)))
            l.append((tx("tax.credit"), num(x.credit)))
            l.append((tx("tax.totalTax"), num(x.totalTax)))
        }
        return l
    }

    static func ruleName(_ rule: TaxRule) -> String {
        switch rule {
        case .lot: return ""
        case .sameDay: return tx("tax.rule.sameDay")
        case .thirtyDay: return tx("tax.rule.thirtyDay")
        case .pool: return tx("tax.rule.pool")
        }
    }

    static func csv(_ r: TaxReport) -> String {
        var out: [String] = []
        out.append(q(tx("tax.csv.summary")))
        for (k, v) in summaryLines(r) { out.append(q(k) + "," + q(v)) }
        out.append("")
        out.append(q(tx("tax.sales")))
        out.append([tx("tax.csv.ticker"), tx("tax.csv.saleDate"), tx("tax.csv.buyDate"), tx("tax.csv.qty"), tx("tax.proceeds"),
                    tx("tax.cost"), tx("tax.gain"), tx("tax.csv.days"), tx("tax.csv.rule")].map(q).joined(separator: ","))
        for d in r.disposals {
            out.append([d.ticker, d.sellDay, d.buyDay ?? "", String(format: "%g", d.quantity), num(d.proceeds), num(d.cost), num(d.gain),
                        d.holdingDays.map(String.init) ?? "", ruleName(d.rule)].map(q).joined(separator: ","))
        }
        out.append("")
        out.append(q(tx("tax.dividends")))
        out.append([tx("tax.csv.ticker"), tx("tax.csv.divDate"), tx("tax.csv.gross"), tx("tax.csv.withheld")].map(q).joined(separator: ","))
        for d in r.dividends { out.append([d.ticker, d.day, num(d.gross), num(d.withheld)].map(q).joined(separator: ",")) }
        out.append("")
        out.append(q(tx("tax.disclaimer")))
        return out.joined(separator: "\n") + "\n"
    }

    static func pdf(_ r: TaxReport) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        let margin: CGFloat = 40
        let width = page.width - margin * 2
        let body = UIFont.systemFont(ofSize: 9)
        let bold = UIFont.boldSystemFont(ofSize: 10)
        let head = UIFont.boldSystemFont(ofSize: 18)
        let small = UIFont.systemFont(ofSize: 7.5)
        return renderer.pdfData { ctx in
            var y: CGFloat = 0
            func newPage() { ctx.beginPage(); y = margin }
            func draw(_ text: String, font: UIFont, color: UIColor = .black, gap: CGFloat = 3) {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let h = ceil((text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                              options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height)
                if y + h > page.height - margin { newPage() }
                (text as NSString).draw(in: CGRect(x: margin, y: y, width: width, height: h), withAttributes: attrs)
                y += h + gap
            }
            // Таблица: колонки по долям ширины.
            func table(_ header: [String], _ rows: [[String]], _ fractions: [CGFloat]) {
                func line(_ cells: [String], _ font: UIFont) {
                    let attrs: [NSAttributedString.Key: Any] = [.font: font]
                    var x = margin
                    var rowH: CGFloat = 0
                    for (i, c) in cells.enumerated() {
                        let w = width * fractions[i] - 4
                        rowH = max(rowH, ceil((c as NSString).boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude),
                                                                          options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height))
                    }
                    if y + rowH > page.height - margin { newPage() }
                    for (i, c) in cells.enumerated() {
                        let w = width * fractions[i]
                        (c as NSString).draw(in: CGRect(x: x, y: y, width: w - 4, height: rowH), withAttributes: attrs)
                        x += w
                    }
                    y += rowH + 3
                }
                line(header, bold)
                for r in rows { line(r, body) }
                y += 6
            }
            newPage()
            draw(tx("tax.title") + " — " + r.yearLabel, font: head, gap: 8)
            for (k, v) in summaryLines(r) { draw("\(k): \(v)", font: body, gap: 2) }
            y += 8
            draw(tx("tax.sales"), font: bold, gap: 4)
            table([tx("tax.csv.ticker"), tx("tax.csv.saleDate"), tx("tax.csv.buyDate"), tx("tax.csv.qty"), tx("tax.proceeds"), tx("tax.cost"), tx("tax.gain"), tx("tax.csv.rule")],
                  r.disposals.map { d in [d.ticker, d.sellDay, d.buyDay ?? "—", String(format: "%g", d.quantity), num(d.proceeds), num(d.cost), num(d.gain), ruleName(d.rule)] },
                  [0.12, 0.14, 0.14, 0.1, 0.13, 0.13, 0.12, 0.12])
            draw(tx("tax.dividends"), font: bold, gap: 4)
            table([tx("tax.csv.ticker"), tx("tax.csv.divDate"), tx("tax.csv.gross"), tx("tax.csv.withheld")],
                  r.dividends.map { [$0.ticker, $0.day, num($0.gross), num($0.withheld)] }, [0.25, 0.25, 0.25, 0.25])
            if !r.warnings.isEmpty {
                draw(tx("tax.special"), font: bold, gap: 4)
                for w in r.warnings { draw("• " + tx("warn." + w), font: body, gap: 2) }
                y += 6
            }
            draw(tx("tax.disclaimer"), font: small, color: .darkGray)
        }
    }
}
