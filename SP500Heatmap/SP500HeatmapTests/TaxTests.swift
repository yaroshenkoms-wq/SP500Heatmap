import Testing
import Foundation
@testable import SP500Heatmap

/// Налоги портфеля: по примеру на каждую страну (числа посчитаны вручную по правилам из tax_rules.json),
/// правила GB, ES 2 месяца, US wash sale, зачёт удержания.
struct TaxTests {
    typealias Tx = MyPortfolio.Transaction

    private static let rules: TaxBundle = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../SP500Heatmap/Resources/TaxRules.json").standardized
        return TaxRules.decode(try! Data(contentsOf: url))!
    }()

    private func c(_ code: String) -> TaxCountry { Self.rules.countries[code]! }

    private func t(_ type: PfTxType, _ day: String, _ q: Double, _ p: Double, ticker: String = "AAA", cur: String,
                   fee: Double = 0, tax: Double = 0) -> Tx {
        Tx(ticker: ticker, indexId: "", type: type, date: PfDay.date(day)!, quantity: q, price: p, currency: cur, fee: fee, tax: tax)
    }

    private func prep(_ code: String, _ txns: [Tx], fx: PfFX = PfFX()) -> TaxData {
        TaxEngine.prepare(transactions: txns, country: c(code), base: .USD, fx: fx)
    }

    private func calc(_ code: String, _ txns: [Tx], _ s: TaxSettings = TaxSettings(), year: Int = 2026) -> (TaxResult, TaxData) {
        let d = prep(code, txns)
        let r = TaxYear.range(year, start: c(code).year)
        let res = TaxEngine.compute(c(code), s, disposals: d.disposals.filter { $0.sellDay >= r.from && $0.sellDay <= r.to },
                                    dividends: d.dividends.filter { $0.day >= r.from && $0.day <= r.to })
        return (res, d)
    }

    private func near(_ a: Double, _ b: Double, _ e: Double = 0.005) -> Bool { abs(a - b) < e }

    // MARK: правила и годы

    @Test func bundleHasAllCountries() {
        #expect(Set(Self.rules.countries.keys) == Set(TaxRules.order))
        #expect(TaxRules.defaultCode(region: "ES", bundle: Self.rules) == "ES")
        #expect(TaxRules.defaultCode(region: "ZZ", bundle: Self.rules) == TaxRules.other)
        #expect(c("ES").confidenceLevel == 0 && c("MX").confidenceLevel == 1)
    }

    @Test func taxYearBounds() {
        #expect(TaxYear.range(2026, start: c("GB").year) == ("2026-04-06", "2027-04-05"))
        #expect(TaxYear.range(2026, start: c("AU").year) == ("2026-07-01", "2027-06-30"))
        #expect(TaxYear.range(2026, start: c("ES").year) == ("2026-01-01", "2026-12-31"))
        #expect(TaxYear.year(containing: "2026-04-05", start: c("GB").year) == 2025)
        #expect(TaxYear.label(2026, start: c("GB").year) == "2026/27")
        #expect(c("GB").filing.to.day(forYear: 2026) == "2028-01-31")
    }

    // MARK: ES

    @Test func spainSavingsScaleWithForeignCredit() {
        // Купил 100 по 10, продал по 15 → +500. Дивиденд SAP.DE 200 с удержанием 30 (15 %).
        // База 700 * 19 % = 133: на прирост 95, на дивиденд 38; зачёт min(30, 15 % * 200, 38) = 30; итого 103.
        let txns = [t(.buy, "2025-01-10", 100, 10, cur: "EUR"), t(.sell, "2026-03-10", 100, 15, cur: "EUR"),
                    t(.dividend, "2026-05-01", 100, 2, ticker: "SAP.DE", cur: "EUR", tax: 30)]
        let (r, _) = calc("ES", txns)
        #expect(near(r.net, 500)); #expect(near(r.gainsTax, 95)); #expect(near(r.divTax, 38))
        #expect(near(r.credit, 30)); #expect(near(r.totalTax, 103))
    }

    @Test func spainBracketsAbove6000() {
        let d = TaxDisposal(ticker: "A", sellId: UUID(), sellDay: "2026-02-01", buyDay: "2025-01-01", quantity: 1, proceeds: 10000, cost: 0)
        let r = TaxEngine.compute(c("ES"), TaxSettings(), disposals: [d], dividends: [])
        #expect(near(r.gainsTax, 6000 * 0.19 + 4000 * 0.21))   // 1 980
    }

    @Test func spainTwoMonthRule() {
        let base = [t(.buy, "2026-01-05", 10, 10, cur: "EUR"), t(.sell, "2026-03-01", 10, 8, cur: "EUR")]
        let inside = base + [t(.buy, "2026-04-15", 10, 8, cur: "EUR")]
        var (_, d) = calc("ES", inside)
        var flags = TaxEngine.flags(country: c("ES"), disposals: d.disposals, buys: d.buys)
        #expect(flags.count == 1 && flags[0].kind == .washLoss && flags[0].otherDay == "2026-04-15")
        let outside = base + [t(.buy, "2026-05-10", 10, 8, cur: "EUR")]
        (_, d) = calc("ES", outside)
        flags = TaxEngine.flags(country: c("ES"), disposals: d.disposals, buys: d.buys)
        #expect(flags.isEmpty)
        // Покупка ДО продажи в пределах 2 месяцев тоже считается.
        let before = base + [t(.buy, "2026-02-01", 5, 9, cur: "EUR")]
        (_, d) = calc("ES", before)
        flags = TaxEngine.flags(country: c("ES"), disposals: d.disposals, buys: d.buys)
        #expect(flags.count == 1)
    }

    @Test func spainConvertsEachSideAtItsOwnRate() {
        // Покупка в USD при 1 EUR = 1.10 USD, продажа при 1.25: валютная разница входит в прирост.
        var fx = PfFX()
        fx.series["EUR"] = [PfFX.Point(d: "2020-01-01", r: 1.10), PfFX.Point(d: "2026-01-01", r: 1.25)]
        let d = prep("ES", [t(.buy, "2025-06-01", 10, 110, cur: "USD"), t(.sell, "2026-03-01", 10, 110, cur: "USD")], fx: fx)
        #expect(near(d.disposals[0].cost, 1000, 0.01))          // 1100 USD / 1.10
        #expect(near(d.disposals[0].proceeds, 880, 0.01))       // 1100 USD / 1.25
    }

    // MARK: US

    @Test func usShortAndLongTermWithStacking() {
        // FIFO: 10 шт. из партии 2025-01-02 (долгосрочно, +300) и 5 из 2025-06-02 (краткосрочно, +50).
        // Краткосрочные 50 * 24 % = 12; долгосрочные 300 поверх дохода 60 050 (выше порога 49 450) * 15 % = 45.
        let txns = [t(.buy, "2025-01-02", 10, 100, cur: "USD"), t(.buy, "2025-06-02", 10, 120, cur: "USD"),
                    t(.sell, "2026-03-02", 15, 130, cur: "USD")]
        let (r, _) = calc("US", txns, TaxSettings(userRate: 0.24, usStatus: "single", usIncome: 60000))
        #expect(near(r.shortTerm ?? 0, 50)); #expect(near(r.longTerm ?? 0, 300))
        #expect(near(r.gainsTax, 57))
        // Низкий доход: долгосрочный прирост 300 целиком под 0 %.
        let (low, _) = calc("US", txns, TaxSettings(userRate: 0.24, usStatus: "single", usIncome: 10000))
        #expect(near(low.gainsTax, 12))
    }

    @Test func usWashSaleWarning() {
        let txns = [t(.buy, "2026-01-05", 10, 100, cur: "USD"), t(.sell, "2026-03-01", 10, 90, cur: "USD"),
                    t(.buy, "2026-03-20", 10, 92, cur: "USD")]
        let (_, d) = calc("US", txns)
        let flags = TaxEngine.flags(country: c("US"), disposals: d.disposals, buys: d.buys)
        #expect(flags.count == 1 && flags[0].otherDay == "2026-03-20")
        let later = [t(.buy, "2026-01-05", 10, 100, cur: "USD"), t(.sell, "2026-03-01", 10, 90, cur: "USD"),
                     t(.buy, "2026-04-05", 10, 92, cur: "USD")]
        let (_, d2) = calc("US", later)
        #expect(TaxEngine.flags(country: c("US"), disposals: d2.disposals, buys: d2.buys).isEmpty)   // 35 дней
    }

    @Test func usNetLossDeduction() {
        let (r, _) = calc("US", [t(.buy, "2026-01-05", 100, 100, cur: "USD"), t(.sell, "2026-03-01", 100, 70, cur: "USD")],
                          TaxSettings(userRate: 0.24))
        #expect(near(r.net, -3000)); #expect(near(r.gainsTax, 0))
        #expect(near(r.lossDeduction ?? 0, 3000))
        let (big, _) = calc("US", [t(.buy, "2026-01-05", 100, 100, cur: "USD"), t(.sell, "2026-03-01", 100, 50, cur: "USD")])
        #expect(near(big.carryLoss, 2000))
    }

    // MARK: GB

    @Test func gbSameDayThirtyDayAndPool() {
        let txns = [t(.buy, "2025-05-01", 100, 8, cur: "GBP"),
                    t(.buy, "2026-06-01", 20, 11, cur: "GBP"), t(.sell, "2026-06-01", 50, 12, cur: "GBP"),
                    t(.buy, "2026-06-15", 10, 9, cur: "GBP")]
        let d = prep("GB", txns)
        let byRule = Dictionary(grouping: d.disposals, by: \.rule)
        #expect(byRule[.sameDay]?.count == 1 && near(byRule[.sameDay]![0].gain, 20))      // 240 - 220
        #expect(byRule[.thirtyDay]?.count == 1 && near(byRule[.thirtyDay]![0].gain, 30))  // 120 - 90
        #expect(byRule[.pool]?.count == 1 && near(byRule[.pool]![0].gain, 80))            // 240 - 20 * 8
        #expect(near(d.disposals.reduce(0) { $0 + $1.gain }, 130))
        #expect(d.openLots.count == 1 && near(d.openLots[0].quantity, 80) && near(d.openLots[0].cost, 640))
        let flags = TaxEngine.flags(country: c("GB"), disposals: d.disposals, buys: d.buys)
        #expect(flags.count == 2)
    }

    @Test func gbAllowanceAndBands() {
        let dsp = TaxDisposal(ticker: "A", sellId: UUID(), sellDay: "2026-08-01", buyDay: nil, quantity: 1, proceeds: 10000, cost: 0, rule: .pool)
        let basic = TaxEngine.compute(c("GB"), TaxSettings(gbBand: 0), disposals: [dsp], dividends: [])
        #expect(near(basic.allowanceUsed, 3000)); #expect(near(basic.gainsTax, 7000 * 0.18))
        let higher = TaxEngine.compute(c("GB"), TaxSettings(gbBand: 1), disposals: [dsp], dividends: [])
        #expect(near(higher.gainsTax, 7000 * 0.24))
        // Дивиденды: необлагаемые 500.
        let div = TaxDividend(id: UUID(), ticker: "KO", day: "2026-08-01", gross: 1500, withheld: 225)
        let r = TaxEngine.compute(c("GB"), TaxSettings(gbBand: 0), disposals: [], dividends: [div])
        #expect(near(r.divTax, 1000 * 0.1075)); #expect(near(r.credit, 107.5))
    }

    // MARK: DE, FR, IT, PT

    @Test func germanyFlatWithSharedAllowanceAndCredit() {
        // Прирост 3000 + дивиденды 500 (удержано 75). Необлагаемые 1000 уходят на прирост.
        let d = TaxDisposal(ticker: "A", sellId: UUID(), sellDay: "2026-02-01", buyDay: nil, quantity: 1, proceeds: 3000, cost: 0)
        let div = TaxDividend(id: UUID(), ticker: "KO", day: "2026-03-01", gross: 500, withheld: 75)
        let r = TaxEngine.compute(c("DE"), TaxSettings(), disposals: [d], dividends: [div])
        #expect(near(r.gainsTax, 2000 * 0.26375)); #expect(near(r.divTax, 500 * 0.26375))
        #expect(near(r.credit, 75)); #expect(near(r.totalTax, 527.5 + 131.875 - 75, 0.001))
    }

    @Test func franceAverageCostAndIncomeTaxOnlyCredit() {
        let (r, d) = calc("FR", [t(.buy, "2025-01-01", 10, 100, cur: "EUR"), t(.buy, "2025-03-01", 10, 120, cur: "EUR"),
                                  t(.sell, "2026-02-02", 10, 130, cur: "EUR")])
        #expect(near(r.net, 200)); #expect(near(r.gainsTax, 62.8))      // 10 * (130 - 110) * 31.4 %
        #expect(d.disposals[0].buyDay == nil)
        // Зачёт только против 12,8 % (подоходная часть): дивиденд 1000, удержано 150.
        let div = TaxDividend(id: UUID(), ticker: "KO", day: "2026-03-01", gross: 1000, withheld: 150)
        let q = TaxEngine.compute(c("FR"), TaxSettings(), disposals: [], dividends: [div])
        #expect(near(q.divTax, 314)); #expect(near(q.credit, 128)); #expect(near(q.totalTax, 186))
    }

    @Test func italyLifo() {
        let (r, d) = calc("IT", [t(.buy, "2025-01-01", 10, 100, cur: "EUR"), t(.buy, "2025-06-01", 10, 120, cur: "EUR"),
                                  t(.sell, "2026-02-02", 10, 130, cur: "EUR")])
        #expect(near(r.net, 100)); #expect(near(r.gainsTax, 26))
        #expect(d.disposals[0].buyDay == "2025-06-01")
    }

    @Test func portugalHoldingExclusion() {
        // Куплено 2018-01-02, продано 2026-03-01 (> 8 лет): 30 % прироста исключается. 1000 * 0.7 * 28 % = 196.
        let (r, _) = calc("PT", [t(.buy, "2018-01-02", 100, 10, cur: "EUR"), t(.sell, "2026-03-01", 100, 20, cur: "EUR")])
        #expect(near(r.net, 1000)); #expect(near(r.taxableGains, 700)); #expect(near(r.gainsTax, 196))
        let (young, _) = calc("PT", [t(.buy, "2025-01-02", 100, 10, cur: "EUR"), t(.sell, "2026-03-01", 100, 20, cur: "EUR")])
        #expect(near(young.gainsTax, 280))
    }

    // MARK: NL, MX, CA, AU, BR

    @Test func netherlandsBox3FromJanuaryValue() {
        let txns = [t(.buy, "2025-06-01", 1000, 10, cur: "EUR")]
        let r = TaxEngine.box3(c("NL"), year: 2026, transactions: txns, fx: PfFX()) { _, _ in (100, "EUR") }
        #expect(near(r.value, 100000))
        #expect(near(r.deemedReturn, (100000 - 59357) * 0.06))
        #expect(near(r.tax, (100000 - 59357) * 0.06 * 0.36))
        let none = TaxEngine.box3(c("NL"), year: 2026, transactions: txns, fx: PfFX()) { _, _ in nil }
        #expect(none.missing == 1 && none.tax == 0)
    }

    @Test func mexicoTenPercentAndOrdinaryDividends() {
        let d = TaxDisposal(ticker: "A", sellId: UUID(), sellDay: "2026-02-01", buyDay: nil, quantity: 1, proceeds: 1000, cost: 0)
        let div = TaxDividend(id: UUID(), ticker: "KO", day: "2026-03-01", gross: 100, withheld: 10)
        let r = TaxEngine.compute(c("MX"), TaxSettings(userRate: 0.30), disposals: [d], dividends: [div])
        #expect(near(r.gainsTax, 100)); #expect(near(r.divTax, 30)); #expect(near(r.credit, 10)); #expect(near(r.totalTax, 120))
    }

    @Test func canadaInclusionRate() {
        let (r, _) = calc("CA", [t(.buy, "2025-01-01", 10, 100, cur: "CAD"), t(.sell, "2026-02-02", 10, 200, cur: "CAD")],
                          TaxSettings(userRate: 0.30))
        #expect(near(r.taxableGains, 500)); #expect(near(r.gainsTax, 150))
    }

    @Test func australiaDiscountAndReform() {
        let txns = [t(.buy, "2025-01-01", 100, 10, cur: "AUD"), t(.sell, "2026-08-01", 100, 15, cur: "AUD")]
        let (r, _) = calc("AU", txns, TaxSettings(userRate: 0.30))
        #expect(near(r.net, 500)); #expect(near(r.taxableGains, 250)); #expect(near(r.gainsTax, 75))
        // С 1 июля 2027 скидка не применяется, добавляется предупреждение.
        let late = [t(.buy, "2025-01-01", 100, 10, cur: "AUD"), t(.sell, "2027-08-01", 100, 15, cur: "AUD")]
        let (l, _) = calc("AU", late, TaxSettings(userRate: 0.30), year: 2027)
        #expect(near(l.taxableGains, 500)); #expect(l.notes.contains { $0.key == "note.au.reformSales" })
    }

    @Test func brazilMonthlyExemptionAndForeignAnnual() {
        // Месяц с продажами 10 000 (≤ 20 000): освобождено. Месяц с продажами 30 000: 15 % с прироста 5 000 = 750.
        let txns = [t(.buy, "2025-01-01", 100, 10, ticker: "PETR4.SA", cur: "BRL"), t(.sell, "2026-02-02", 100, 100, ticker: "PETR4.SA", cur: "BRL"),
                    t(.buy, "2025-01-01", 100, 50, ticker: "VALE3.SA", cur: "BRL"), t(.sell, "2026-03-02", 100, 300, ticker: "VALE3.SA", cur: "BRL")]
        let (b3, _) = calc("BR", txns, TaxSettings(channel: "b3"))
        #expect(near(b3.gainsTax, (30000 - 5000) * 0.15))
        // Брокер за рубежом: годовой расчёт 15 % со всего прироста (9 000 + 25 000), без освобождения.
        let (ab, _) = calc("BR", txns, TaxSettings(channel: "abroad"))
        #expect(near(ab.gainsTax, 34000 * 0.15))
    }

    @Test func brazilForeignDividendCreditCappedAtFifteenPercent() {
        let div = TaxDividend(id: UUID(), ticker: "KO", day: "2026-03-01", gross: 100, withheld: 30)
        let r = TaxEngine.compute(c("BR"), TaxSettings(channel: "abroad"), disposals: [], dividends: [div])
        #expect(near(r.divTax, 15)); #expect(near(r.credit, 15)); #expect(near(r.totalTax, 0)); #expect(near(r.excessWithheld, 15))
    }

    @Test func spainCreditCappedAtTreatyRate() {
        // Удержано 30 % у источника (США), договор допускает зачёт только 15 %.
        let div = TaxDividend(id: UUID(), ticker: "KO", day: "2026-03-01", gross: 100, withheld: 30)
        let r = TaxEngine.compute(c("ES"), TaxSettings(), disposals: [], dividends: [div])
        #expect(near(r.divTax, 19)); #expect(near(r.credit, 15)); #expect(near(r.excessWithheld, 15)); #expect(near(r.totalTax, 4))
    }

    // MARK: остальное

    @Test func foreignAssetThresholds() {
        let es = c("ES").reports[0]
        #expect(es.thr == 50000)
        #expect(TaxEngine.reportStatus(es, valueInRuleCurrency: 60000) == .required)
        #expect(TaxEngine.reportStatus(es, valueInRuleCurrency: 40000) == .below)
        let de = c("DE").reports[0]
        #expect(TaxEngine.reportStatus(de, valueInRuleCurrency: 1e9) == .info)
        #expect(c("CA").reports[0].basis == "cost")
    }

    @Test func sellNowEstimate() {
        // Одна партия 2025-01-01 (долгосрочно), рыночная стоимость 1500 при себестоимости 1000: прирост 500 * 15 % = 75.
        let lots = [TaxOpenLot(ticker: "A", openDay: "2025-01-01", quantity: 10, cost: 1000)]
        let res = TaxEngine.sellNow(c("US"), TaxSettings(userRate: 0.24, usIncome: 60000), today: "2026-12-10", yearDisposals: [],
                                    yearDividends: [], lots: lots, values: ["A": 1500])
        #expect(res.count == 1 && near(res[0].gain, 500) && near(res[0].tax, 75))
    }

    @Test func otherCountrySummaryHasNoTax() {
        let p = MyPortfolio(name: "x", baseCurrency: .EUR, transactions: [
            t(.buy, "2025-01-01", 10, 10, cur: "EUR"), t(.sell, "2026-02-02", 10, 12, cur: "EUR"),
            t(.dividend, "2026-03-01", 10, 1, cur: "EUR", tax: 1.5)])
        let rep = TaxReportBuilder.build(name: "x", portfolios: [p], all: [p], code: TaxRules.other, year: 2026, settings: TaxSettings(),
                                         brokerAbroad: true, base: .EUR, fx: PfFX(), quotes: [:], meta: [:], price: { _, _ in nil }, today: "2026-12-10")
        #expect(rep.country == nil && near(rep.result.net, 20) && near(rep.result.divGross, 10) && near(rep.result.divWithheld, 1.5))
        #expect(rep.result.totalTax == 0 && rep.warnings == ["other.noRates"])
    }

    @Test func reportAndCSVForSpain() {
        let p = MyPortfolio(name: "Main", baseCurrency: .EUR, transactions: [
            t(.buy, "2025-01-10", 100, 10, ticker: "AAA", cur: "EUR"), t(.sell, "2026-03-10", 100, 15, ticker: "AAA", cur: "EUR")])
        let rep = TaxReportBuilder.build(name: "Main", portfolios: [p], all: [p], code: "ES", year: 2026, settings: TaxSettings(),
                                         brokerAbroad: true, base: .EUR, fx: PfFX(), quotes: [:], meta: [:], price: { _, _ in nil }, today: "2026-12-10")
        #expect(near(rep.result.gainsTax, 95)); #expect(rep.lines.count == 2)
        #expect(rep.filingDay == "2027-06-30")
        let csv = TaxExport.csv(rep)
        #expect(csv.contains("AAA,2026-03-10,2025-01-10,100,1500.00,1000.00,500.00"))
        #expect(!TaxExport.pdf(rep).isEmpty)
    }
}
