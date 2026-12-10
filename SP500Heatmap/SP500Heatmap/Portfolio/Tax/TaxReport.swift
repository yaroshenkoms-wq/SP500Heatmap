import Foundation

/// Всё, что показывает экран «Налоги» и что уходит в CSV/PDF.
struct TaxReport {
    struct ReportLine: Identifiable, Equatable {
        var rule: TaxReportRule
        var value: Double?          // стоимость (или себестоимость) в валюте порога
        var status: TaxEngine.ReportStatus
        var id: String { rule.name }
    }

    var name = ""
    var code = TaxRules.other
    var country: TaxCountry?
    var currency = "USD"
    var year = 0
    var yearLabel = ""
    var from = ""
    var to = ""
    var settings = TaxSettings()
    var disposals: [TaxDisposal] = []
    var dividends: [TaxDividend] = []
    var result = TaxResult()
    var flags: [TaxFlag] = []
    var flaggedLoss = 0.0
    var sellNow: [TaxSellNow] = []
    var sellNowYearLabel = ""
    var lines: [ReportLine] = []
    var box3: TaxEngine.Box3Result?
    var ivafe: Double?
    var missingFX = false
    var oversold = false
    var warnings: [String] = []
    var filingDay: String?
    var extensionDay: String?
    var filingApprox = false
    var years: [Int] = []

    func flag(for d: TaxDisposal) -> TaxFlag? { flags.first { $0.disposalId == d.id } }
}

enum TaxReportBuilder {
    /// Налоговые годы, в которых есть сделки (плюс текущий), по убыванию.
    static func years(transactions: [MyPortfolio.Transaction], start: [Int], today: String) -> [Int] {
        var set: Set<Int> = [TaxYear.year(containing: today, start: start)]
        for t in transactions where t.type != .buy { set.insert(TaxYear.year(containing: t.day, start: start)) }
        return set.sorted(by: >)
    }

    static func build(name: String, portfolios: [MyPortfolio], all: [MyPortfolio], code: String, year: Int?,
                      settings: TaxSettings, brokerAbroad: Bool, base: PfBase, fx: PfFX, quotes: [String: PfQuote],
                      meta: [String: PfMeta], price: (String, String) -> (Double, String)?, today: String = PfDay.today) -> TaxReport {
        var rep = TaxReport()
        let country = TaxRules.country(code)
        let start = country?.year ?? [1, 1]
        let txns = portfolios.flatMap(\.transactions)
        let cur = country?.cur ?? base.rawValue
        let curBase = PfBase(rawValue: cur) ?? base
        let y = year ?? TaxYear.year(containing: today, start: start)
        let range = TaxYear.range(y, start: start)
        let data = TaxEngine.prepare(transactions: txns, country: country, base: base, fx: fx)

        rep.name = name; rep.code = country == nil ? TaxRules.other : code; rep.country = country; rep.currency = cur
        rep.year = y; rep.yearLabel = TaxYear.label(y, start: start); rep.from = range.from; rep.to = range.to
        rep.settings = settings
        rep.missingFX = data.missingFX; rep.oversold = data.oversold
        rep.years = years(transactions: txns, start: start, today: today)
        func inRange(_ d: String, _ r: (from: String, to: String)) -> Bool { d >= r.from && d <= r.to }
        rep.disposals = data.disposals.filter { inRange($0.sellDay, range) }.sorted { ($0.sellDay, $0.ticker) < ($1.sellDay, $1.ticker) }
        rep.dividends = data.dividends.filter { inRange($0.day, range) }.sorted { $0.day < $1.day }

        guard let c = country else {
            var r = TaxResult()
            r.gains = rep.disposals.reduce(0) { $0 + max($1.gain, 0) }
            r.losses = rep.disposals.reduce(0) { $0 + max(-$1.gain, 0) }
            r.net = r.gains - r.losses
            r.divGross = rep.dividends.reduce(0) { $0 + $1.gross }
            r.divWithheld = rep.dividends.reduce(0) { $0 + $1.withheld }
            rep.result = r
            rep.warnings = ["other.noRates"]
            return rep
        }

        rep.result = TaxEngine.compute(c, settings, disposals: rep.disposals, dividends: rep.dividends)
        rep.flags = TaxEngine.flags(country: c, disposals: rep.disposals, buys: data.buys)
        let flaggedIds = Set(rep.flags.filter { $0.kind == .washLoss }.map(\.disposalId))
        rep.flaggedLoss = rep.disposals.filter { flaggedIds.contains($0.id) }.reduce(0) { $0 + max(-$1.gain, 0) }

        // «Если продать сейчас» — для текущего налогового года.
        if c.kind != "box3" {
            let cy = TaxYear.year(containing: today, start: start)
            let cr = TaxYear.range(cy, start: start)
            let res = PfCalc.compute(transactions: txns, base: curBase, fx: fx, quotes: quotes, meta: meta, method: .fifo)
            var values: [String: Double] = [:]
            for h in res.holdings { if let v = h.value { values[h.ticker] = v } }
            rep.sellNow = TaxEngine.sellNow(c, settings, today: today,
                                            yearDisposals: data.disposals.filter { inRange($0.sellDay, cr) },
                                            yearDividends: data.dividends.filter { inRange($0.day, cr) },
                                            lots: data.openLots, values: values)
            rep.sellNowYearLabel = TaxYear.label(cy, start: start)
        } else {
            rep.box3 = TaxEngine.box3(c, year: y, transactions: txns, fx: fx, price: price)
        }

        // Пороги деклараций: стоимость ВСЕХ портфелей приложения.
        let allTx = all.flatMap(\.transactions)
        for rule in c.reports {
            var value: Double?
            if brokerAbroad, let rc = rule.cur, let rb = PfBase(rawValue: rc), rule.thr != nil {
                let s = PfCalc.compute(transactions: allTx, base: rb, fx: fx, quotes: quotes, meta: meta, method: .fifo).summary
                value = rule.basis == "cost" ? s.cost : s.value
            }
            let status: TaxEngine.ReportStatus = !brokerAbroad ? .info : (value.map { TaxEngine.reportStatus(rule, valueInRuleCurrency: $0) } ?? .info)
            rep.lines.append(TaxReport.ReportLine(rule: rule, value: value, status: status))
        }
        if c.code == "IT", settings.channel == "declarative", let r = c.ivafe {
            let v = PfCalc.compute(transactions: txns, base: curBase, fx: fx, quotes: quotes, meta: meta, method: .fifo).summary.value
            rep.ivafe = v * r
        }

        rep.warnings = c.warn.filter { w in
            if w == "br.etf" { return settings.channel == "b3" }
            if w == "br.abroad" { return settings.channel != "b3" }
            return true
        }
        if c.code == "IT" { rep.warnings.insert(settings.channel == "declarative" ? "it.declarative" : "it.administered", at: 0) }
        rep.filingDay = c.filing.to.day(forYear: y)
        rep.extensionDay = c.filing.ext?.day(forYear: y)
        rep.filingApprox = c.filing.approx == true
        return rep
    }
}
