import Testing
import Foundation
@testable import SP500Heatmap

final class FakeCloud: PfCloud {
    var storage: [String: Data] = [:]
    func data(forKey key: String) -> Data? { storage[key] }
    func set(_ data: Data, forKey key: String) { storage[key] = data }
    func remove(forKey key: String) { storage[key] = nil }
    var allKeys: [String] { Array(storage.keys) }
    func synchronize() {}
    var totalBytes: Int { storage.values.reduce(0) { $0 + $1.count } }
}

/// Хранение портфелей формата 2, миграция с 1.1, лимит iCloud, порядок.
@MainActor
struct PfStoreV2Tests {
    typealias Tx = MyPortfolio.Transaction

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pf-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func defaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "pf-test-" + UUID().uuidString)!
        return d
    }
    private func tx(_ day: String = "2025-01-02", _ q: Double = 1, ticker: String = "AAA") -> Tx {
        Tx(ticker: ticker, indexId: "sp500", type: .buy, date: PfDay.date(day)!, quantity: q, price: 10, currency: "USD")
    }

    /// Файл и ключ iCloud в точности такие, какие писала версия 1.1 (короткие ключи, без новых полей).
    private let recent = Int(Date().timeIntervalSince1970) - 86400
    private var v1Local: String { """
    [{"i":"11111111-1111-1111-1111-111111111111","n":"Main","b":"EUR","m":"sp500","u":1700000000,
      "x":[{"i":"AAAAAAAA-0000-0000-0000-000000000001","k":"AAPL","x":"sp500","y":"buy","d":"2024-01-10","q":3,"p":150.5,"c":"USD","f":1.25},
           {"i":"AAAAAAAA-0000-0000-0000-000000000002","k":"AAPL","y":"dividend","d":"2024-03-10","q":3,"p":0.24,"c":"USD"}]},
     {"i":"22222222-2222-2222-2222-222222222222","n":"Old","b":"USD","m":"nasdaq100","u":\(recent),"d":true,"x":[]}]
    """ }
    private static let v1Cloud = """
    [{"i":"33333333-3333-3333-3333-333333333333","n":"From iPad","b":"USD","m":"sp500","u":1700000500,
      "x":[{"i":"BBBBBBBB-0000-0000-0000-000000000001","k":"MSFT","y":"buy","d":"2024-02-01","q":1,"p":400,"c":"USD"}]}]
    """

    @Test func migratesVersion11DataWithoutLoss() throws {
        let dir = tempDir()
        let legacy = dir.appendingPathComponent("my_portfolios.json")
        try v1Local.write(to: legacy, atomically: true, encoding: .utf8)
        let cloud = FakeCloud()
        cloud.storage[MyPortfolioStore.legacyCloudKey] = Data(Self.v1Cloud.utf8)
        let d = defaults()
        d.set("11111111-1111-1111-1111-111111111111", forKey: "myPortfolioSelected")

        let v2 = dir.appendingPathComponent("my_portfolios_v2.json")
        let store = MyPortfolioStore(fileURL: v2, useCloud: true, cloud: cloud, defaults: d, legacyFileURL: legacy)

        #expect(store.all.count == 3)
        let main = try #require(store.all.first { $0.name == "Main" })
        #expect(main.baseCurrency == .EUR && main.transactions.count == 2 && main.benchmark == "sp500")
        let buy = main.transactions[0]
        #expect(buy.ticker == "AAPL" && buy.quantity == 3 && buy.price == 150.5 && buy.fee == 1.25 && buy.tax == 0 && buy.ref == "")
        #expect(main.transactions[1].type == .dividend && main.transactions[1].indexId == "")
        #expect(store.all.first { $0.name == "Old" }?.deleted == true)
        #expect(store.portfolios.map(\.name).sorted() == ["From iPad", "Main"])
        #expect(store.selected?.name == "Main")                       // выбранный портфель сохранился

        // Новый формат записан на диск и в облако (по ключу на портфель), старый ключ облака убран, старый файл не тронут.
        #expect(FileManager.default.fileExists(atPath: v2.path))
        #expect(cloud.storage[MyPortfolioStore.legacyCloudKey] == nil)
        #expect(cloud.allKeys.filter { $0.hasPrefix(MyPortfolioStore.cloudPrefix) }.count == 3)
        #expect(try String(contentsOf: legacy, encoding: .utf8) == v1Local)

        // Повторный запуск: те же данные, без повторной миграции и дублей.
        let again = MyPortfolioStore(fileURL: v2, useCloud: true, cloud: cloud, defaults: d, legacyFileURL: legacy)
        #expect(again.all.count == 3)
        #expect(again.all.first { $0.name == "Main" }?.transactions == main.transactions)
    }

    @Test func migrationWorksWithoutCloudAndWithoutLegacyKey() throws {
        let dir = tempDir()
        let legacy = dir.appendingPathComponent("my_portfolios.json")
        try v1Local.write(to: legacy, atomically: true, encoding: .utf8)
        let store = MyPortfolioStore(fileURL: dir.appendingPathComponent("v2.json"), useCloud: false, defaults: defaults(), legacyFileURL: legacy)
        #expect(store.portfolios.count == 1 && store.portfolios[0].transactions.count == 2)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("v2.json").path))
    }

    @Test func freshInstallHasNoPortfolios() {
        let dir = tempDir()
        let store = MyPortfolioStore(fileURL: dir.appendingPathComponent("v2.json"), useCloud: true, cloud: FakeCloud(), defaults: defaults(), legacyFileURL: nil)
        #expect(store.portfolios.isEmpty && store.selected == nil && !store.isCombined)
    }

    @Test func newFieldsSurviveSaveAndReload() throws {
        let dir = tempDir()
        let url = dir.appendingPathComponent("v2.json")
        let cloud = FakeCloud()
        let d = defaults()
        let store = MyPortfolioStore(fileURL: url, useCloud: true, cloud: cloud, defaults: d, legacyFileURL: nil)
        let p = store.create(name: "Swiss", base: .CHF)
        var t = tx(); t.tax = 0.5; t.ref = "tr:1"; t.type = .dividend
        store.upsert(t, in: p.id)
        let reloaded = MyPortfolioStore(fileURL: url, useCloud: false, defaults: d, legacyFileURL: nil)
        let q = try #require(reloaded.portfolios.first)
        #expect(q.baseCurrency == .CHF && q.transactions[0].tax == 0.5 && q.transactions[0].ref == "tr:1")
        // И через облако на «другом устройстве».
        let other = MyPortfolioStore(fileURL: dir.appendingPathComponent("other.json"), useCloud: true, cloud: cloud, defaults: defaults(), legacyFileURL: nil)
        #expect(other.portfolios.first?.transactions.first?.tax == 0.5)
    }

    @Test func orderRenameBaseAndDelete() {
        let dir = tempDir()
        let store = MyPortfolioStore(fileURL: dir.appendingPathComponent("v2.json"), useCloud: false, defaults: defaults(), legacyFileURL: nil)
        let a = store.create(name: "A", base: .EUR), b = store.create(name: "B", base: .USD), c = store.create(name: "C", base: .GBP)
        #expect(store.portfolios.map(\.name) == ["A", "B", "C"] && store.selectedId == c.id)
        store.move(from: IndexSet(integer: 2), to: 0)
        #expect(store.portfolios.map(\.name) == ["C", "A", "B"])
        store.rename(b.id, to: "  Bonds  ")
        store.rename(a.id, to: "   ")                                 // пустое имя игнорируется
        store.setBase(a.id, .JPY)
        #expect(store.portfolios.map(\.name) == ["C", "A", "Bonds"] && store.portfolios[1].baseCurrency == .JPY)
        store.delete(c.id)
        #expect(store.portfolios.map(\.name) == ["A", "Bonds"] && store.selected?.id == a.id)
        #expect(store.all.first { $0.id == c.id }?.deleted == true)
        // Порядок переживает перезапуск.
        let again = MyPortfolioStore(fileURL: dir.appendingPathComponent("v2.json"), useCloud: false, defaults: defaults(), legacyFileURL: nil)
        #expect(again.portfolios.map(\.name) == ["A", "Bonds"])
    }

    @Test func combinedModeNeedsTwoPortfolios() {
        let store = MyPortfolioStore(fileURL: tempDir().appendingPathComponent("v2.json"), useCloud: false, defaults: defaults(), legacyFileURL: nil)
        _ = store.create(name: "A", base: .EUR)
        store.showAll = true
        #expect(!store.isCombined)
        _ = store.create(name: "B", base: .EUR)                       // создание нового портфеля выходит из режима «все вместе»
        #expect(!store.showAll)
        store.showAll = true
        #expect(store.isCombined)
    }

    @Test func cloudBudgetSkipsOnlyWhatDoesNotFit() {
        let cloud = FakeCloud()
        let store = MyPortfolioStore(fileURL: tempDir().appendingPathComponent("v2.json"), useCloud: true, cloud: cloud, defaults: defaults(), legacyFileURL: nil)
        let small = store.create(name: "Small", base: .EUR)
        store.add([tx()], to: small.id)
        // Огромный портфель со случайными числами (плохо сжимается): точно больше бюджета.
        var big = store.create(name: "Huge", base: .USD)
        var rng = SystemRandomNumberGenerator()
        let origin = PfDay.date("2024-01-01")!
        var many: [Tx] = []
        many.reserveCapacity(60_000)
        for i in 0..<60_000 {
            let ticker = "T\(Int.random(in: 0..<9_999_999, using: &rng))"
            let date = origin.addingTimeInterval(Double(i % 300) * 86400)
            let qty = Double.random(in: 1...1000, using: &rng)
            let price = Double.random(in: 1...900, using: &rng)
            many.append(Tx(ticker: ticker, indexId: "", type: .buy, date: date, quantity: qty, price: price, currency: "USD"))
        }
        big.transactions = many
        store.update(big)
        #expect(store.cloudSkipped && store.skippedIds == [big.id])
        #expect(cloud.totalBytes <= MyPortfolioStore.cloudBudget)
        #expect(cloud.storage[MyPortfolioStore.cloudPrefix + small.id.uuidString] != nil)
        #expect(cloud.storage[MyPortfolioStore.cloudPrefix + big.id.uuidString] == nil)
        // Данные большого портфеля на устройстве целы.
        #expect(store.portfolios.first { $0.id == big.id }?.transactions.count == 60_000)
        // Уменьшили — снова синхронизируется.
        var smaller = big; smaller.transactions = Array(big.transactions.prefix(10))
        store.update(smaller)
        #expect(!store.cloudSkipped && cloud.storage[MyPortfolioStore.cloudPrefix + big.id.uuidString] != nil)
    }

    @Test func compressionKeepsTypicalPortfolioFarUnderOneMegabyte() throws {
        // 5 000 сделок — очень большой личный портфель.
        let tickers = ["AAPL", "MSFT", "SAN.MC", "NVDA"]
        let start = PfDay.date("2020-01-01")!
        var txns: [Tx] = []
        for i in 0..<5_000 {
            let kind: PfTxType = i % 7 == 0 ? .sell : .buy
            let date = start.addingTimeInterval(Double(i % 1500) * 86400)
            let qty = Double(1 + i % 20)
            let price = 50 + Double(i % 300) / 3
            txns.append(Tx(ticker: tickers[i % 4], indexId: "sp500", type: kind, date: date, quantity: qty, price: price, currency: "USD", fee: 1))
        }
        let json = try JSONEncoder().encode(MyPortfolio(name: "Big", transactions: txns))
        let packed = try #require(MyPortfolioStore.compress(json))
        #expect(json.count > packed.count * 2)
        #expect(MyPortfolioStore.decompress(packed) == json)
        #expect(packed.count < 300_000)
    }

    @Test func newerEditWinsAcrossDevices() {
        let cloud = FakeCloud()
        let one = MyPortfolioStore(fileURL: tempDir().appendingPathComponent("v2.json"), useCloud: true, cloud: cloud, defaults: defaults(), legacyFileURL: nil)
        let p = one.create(name: "Shared", base: .EUR)
        let two = MyPortfolioStore(fileURL: tempDir().appendingPathComponent("v2.json"), useCloud: true, cloud: cloud, defaults: defaults(), legacyFileURL: nil)
        #expect(two.portfolios.first?.id == p.id)
        two.rename(p.id, to: "Renamed")
        Thread.sleep(forTimeInterval: 0.01)
        one.delete(p.id)                                              // позже по времени — удаление побеждает
        let merged = MyPortfolioStore.merge(local: two.all, remote: one.all)
        #expect(merged.first?.deleted == true)
    }
}

/// Партии: средняя цена и FIFO, дивиденды с удержанием, валюта на дату сделки, правка количества.
struct PfLedgerTests {
    typealias Tx = MyPortfolio.Transaction
    private func tx(_ type: PfTxType, _ day: String, _ q: Double, _ p: Double, fee: Double = 0, tax: Double = 0,
                    ticker: String = "AAA", cur: String = "USD") -> Tx {
        Tx(ticker: ticker, indexId: "sp500", type: type, date: PfDay.date(day)!, quantity: q, price: p, currency: cur, fee: fee, tax: tax)
    }
    private let seq = [("2025-01-01", 10.0, 100.0), ("2025-02-01", 10.0, 120.0)]

    @Test func fifoLotsAndRealizedPieces() {
        let txns = [tx(.buy, "2025-01-01", 10, 100), tx(.buy, "2025-02-01", 10, 120), tx(.sell, "2025-03-01", 15, 130, fee: 3)]
        let l = PfLedger.build(transactions: txns, method: .fifo, base: .USD, fx: PfFX())
        #expect(l.openLots.count == 1 && l.openLots[0].openDay == "2025-02-01" && l.openLots[0].quantity == 5)
        #expect(abs(l.openLots[0].costBase - 600) < 1e-9)
        #expect(l.gains.count == 2)
        #expect(l.gains[0].buyDay == "2025-01-01" && l.gains[0].quantity == 10 && l.gains[0].holdingDays == 59)
        // Выручка 15*130 - 3 = 1947; 10/15 и 5/15 от неё.
        #expect(abs(l.gains[0].proceeds - 1298) < 1e-9 && abs(l.gains[1].proceeds - 649) < 1e-9)
        #expect(abs(l.gains[0].gain - 298) < 1e-9 && abs(l.gains[1].gain - 49) < 1e-9)
        #expect(abs(l.realizedBase() - 347) < 1e-9)
        #expect(abs(l.invested - 2200) < 1e-9)
    }

    @Test func averageMethodPoolsCost() {
        let txns = [tx(.buy, "2025-01-01", 10, 100), tx(.buy, "2025-02-01", 10, 120), tx(.sell, "2025-03-01", 15, 130)]
        let l = PfLedger.build(transactions: txns, method: .average, base: .USD, fx: PfFX())
        #expect(l.openLots.count == 1 && l.openLots[0].quantity == 5 && abs(l.openLots[0].unitCostTxn - 110) < 1e-9)
        #expect(l.gains.count == 1 && l.gains[0].buyDay == nil && l.gains[0].holdingDays == nil)
        #expect(abs(l.gains[0].gain - 15 * (130 - 110)) < 1e-9)       // 300 против 350 по FIFO
    }

    @Test func calcDisplaysAverageWhenAsked() {
        let txns = [tx(.buy, "2025-01-01", 10, 100), tx(.buy, "2025-02-01", 10, 120), tx(.sell, "2025-03-01", 15, 130)]
        let quotes = ["AAA": PfQuote(last: 140, prev: nil, currency: "USD", day: nil)]
        let fifo = PfCalc.compute(transactions: txns, base: .USD, fx: PfFX(), quotes: quotes, meta: [:])
        let avg = PfCalc.compute(transactions: txns, base: .USD, fx: PfFX(), quotes: quotes, meta: [:], method: PfLotMethod.display)
        #expect(PfLotMethod.display == .average)
        #expect(abs(fifo.holdings[0].avgCost - 120) < 1e-9 && abs(avg.holdings[0].avgCost - 110) < 1e-9)
        #expect(abs(fifo.summary.realized - 350) < 1e-9 && abs(avg.summary.realized - 300) < 1e-9)
        // Итоговая прибыль одинакова: способ учёта делит её между реализованной и нереализованной частями.
        #expect(abs(fifo.summary.totalPL - avg.summary.totalPL) < 1e-9)
    }

    @Test func dividendWithholdingReducesNet() {
        let txns = [tx(.buy, "2025-01-01", 10, 100), tx(.dividend, "2025-03-01", 10, 1, fee: 0.2, tax: 1.5)]
        let l = PfLedger.build(transactions: txns, method: .fifo, base: .USD, fx: PfFX())
        let d = l.dividends[0]
        #expect(d.gross == 10 && d.withholding == 1.5 && abs(d.net - 8.3) < 1e-9)
        #expect(abs(l.dividendsNetBase() - 8.3) < 1e-9 && abs(l.withholdingBase() - 1.5) < 1e-9)
        let r = PfCalc.compute(transactions: txns, base: .USD, fx: PfFX(), quotes: [:], meta: [:])
        #expect(abs(r.summary.dividends - 8.3) < 1e-9 && abs(r.summary.withholding - 1.5) < 1e-9)
    }

    @Test func currencyUsesRateOfEachTradeDate() {
        // 1 EUR = 1.10 USD в январе и 1.20 в марте. Портфель в EUR, бумага в USD.
        let fx = PfFX(series: ["EUR": [.init(d: "2025-01-01", r: 1.10), .init(d: "2025-03-01", r: 1.20)]])
        let txns = [tx(.buy, "2025-01-10", 10, 110), tx(.sell, "2025-03-10", 10, 132, tax: 0), tx(.dividend, "2025-03-12", 10, 1.2, tax: 1.2)]
        let l = PfLedger.build(transactions: txns, method: .fifo, base: .EUR, fx: fx)
        #expect(abs(l.invested - 1000) < 1e-9)                         // 1100 USD / 1.10
        let g = l.gains[0]
        #expect(abs(g.costBase - 1000) < 1e-9 && abs(g.proceedsBase - 1100) < 1e-9 && abs(g.gainBase - 100) < 1e-9)   // 1320 / 1.20
        #expect(abs(g.gain - 220) < 1e-9)                              // в валюте сделки (USD) — отдельно от базовой
        #expect(abs(l.dividends[0].withholdingBase - 1.0) < 1e-9 && abs(l.dividends[0].netBase - 9.0) < 1e-9)
        #expect(!l.missingFX)
    }

    @Test func missingRateIsFlagged() {
        let l = PfLedger.build(transactions: [tx(.buy, "2025-01-01", 1, 10, cur: "CHF")], method: .fifo, base: .EUR, fx: PfFX())
        #expect(l.missingFX)
    }

    @Test func oversellIsReportedNotInvented() {
        let l = PfLedger.build(transactions: [tx(.buy, "2025-01-01", 4, 10), tx(.sell, "2025-02-01", 10, 20)], method: .fifo, base: .USD, fx: PfFX())
        #expect(l.oversells == [PfOversell(ticker: "AAA", day: "2025-02-01", missingQuantity: 6)])
        #expect(abs(l.realizedBase() - 40) < 1e-9 && l.openLots.isEmpty)
    }

    @Test func adjustmentChangesQuantityWithoutTouchingHistory() throws {
        let base = [tx(.buy, "2025-01-01", 10, 100), tx(.buy, "2025-02-01", 10, 120)]
        let more = try #require(PfCalc.adjustmentTransaction(ticker: "AAA", indexId: "sp500", currentQuantity: 20, newQuantity: 25,
                                                             avgCost: 110, currency: "USD", day: "2025-03-01"))
        #expect(more.type == .buy && more.quantity == 5 && more.ref == "adjust")
        let less = try #require(PfCalc.adjustmentTransaction(ticker: "AAA", indexId: "sp500", currentQuantity: 20, newQuantity: 12,
                                                             avgCost: 110, currency: "USD", day: "2025-03-01"))
        #expect(less.type == .sell && less.quantity == 8)
        let r = PfCalc.compute(transactions: base + [less], base: .USD, fx: PfFX(), quotes: [:], meta: [:], method: .average)
        #expect(r.holdings[0].quantity == 12 && abs(r.holdings[0].avgCost - 110) < 1e-9)   // средняя цена не изменилась
        #expect(abs(r.summary.realized) < 1e-9)                                           // «корректировка» не создаёт прибыли
        #expect(PfCalc.adjustmentTransaction(ticker: "AAA", indexId: "", currentQuantity: 5, newQuantity: 5, avgCost: 1, currency: "USD", day: "2025-03-01") == nil)
        #expect(PfCalc.adjustmentTransaction(ticker: "AAA", indexId: "", currentQuantity: 5, newQuantity: -1, avgCost: 1, currency: "USD", day: "2025-03-01") == nil)
    }

    @Test func combineSumsPortfoliosInOneBase() {
        let q = ["AAA": PfQuote(last: 150, prev: 148, currency: "USD", day: nil)]
        let a = PfCalc.compute(transactions: [tx(.buy, "2025-01-01", 10, 100)], base: .USD, fx: PfFX(), quotes: q, meta: [:])
        let b = PfCalc.compute(transactions: [tx(.buy, "2025-01-01", 5, 130), tx(.dividend, "2025-02-01", 5, 1)], base: .USD, fx: PfFX(), quotes: q, meta: [:])
        let all = PfCalc.combine([a, b])
        #expect(all.holdings.count == 1 && all.holdings[0].quantity == 15)
        #expect(abs(all.holdings[0].avgCost - (10 * 100 + 5 * 130) / 15) < 1e-9)
        #expect(abs(all.summary.value - 2250) < 1e-9 && abs(all.summary.cost - 1650) < 1e-9)
        #expect(abs(all.summary.unrealized - 600) < 1e-9 && abs(all.summary.dividends - 5) < 1e-9)
        #expect(abs(all.summary.invested - 1650) < 1e-9 && abs(all.holdings[0].weight - 100) < 1e-9)
        #expect(abs(all.summary.todayChange - 30) < 1e-9)
    }

    // MARK: карта: доходность за период

    private func closes(_ pairs: [(String, Double)]) -> [DailyClose] { pairs.map { DailyClose(date: $0.0, close: $0.1) } }

    @Test func mapPeriodPercent() {
        let c = closes([("2023-12-29", 80), ("2024-01-31", 90), ("2024-05-31", 100), ("2024-06-24", 105), ("2024-06-28", 110), ("2024-07-01", 121)])
        #expect(abs(PfMapPeriod.day.percent(closes: c, today: "2024-07-01")! - 10) < 1e-9)                    // 110 → 121
        #expect(abs(PfMapPeriod.ytd.percent(closes: c, today: "2024-07-01")! - 51.25) < 1e-9)                // от 80 (последнее закрытие 2023)
        #expect(abs(PfMapPeriod.week.percent(closes: c, today: "2024-07-01")! - (121 / 105 - 1) * 100) < 1e-9) // 24.06 — ближайшее не позже 24.06
        #expect(abs(PfMapPeriod.month.percent(closes: c, today: "2024-07-01")! - 21) < 1e-9)                // 31.05 (100) → 121
        #expect(PfMapPeriod.year.percent(closes: c, today: "2024-07-01") == nil)                              // истории меньше года
        #expect(PfMapPeriod.total.percent(closes: c) == nil)
        #expect(PfMapPeriod.day.percent(closes: closes([("2024-07-01", 5)])) == nil)
    }
}

/// Защита портфелей: включение требует подтверждения, фон закрывает.
@MainActor
struct PfLockTests {
    final class FakeAuth: PfAuthenticator {
        var available = true
        var result = true
        var calls = 0
        func canAuthenticate() -> Bool { available }
        func authenticate(reason: String) async -> Bool { calls += 1; return result }
    }
    private func make(_ auth: FakeAuth) -> (PfLock, UserDefaults) {
        let d = UserDefaults(suiteName: "lock-test-" + UUID().uuidString)!
        return (PfLock(authenticator: auth, defaults: d), d)
    }

    @Test func disabledByDefaultAndNeverLocks() async {
        let (lock, _) = make(FakeAuth())
        #expect(!lock.isEnabled && !lock.needsUnlock)
        #expect(await lock.unlock())
    }

    @Test func enablingNeedsSuccessfulAuthentication() async {
        let auth = FakeAuth()
        let (lock, d) = make(auth)
        auth.result = false
        #expect(await lock.setEnabled(true) == .cancelled)
        #expect(!d.bool(forKey: PfLock.enabledKey))
        auth.result = true
        #expect(await lock.setEnabled(true) == .done)
        #expect(lock.isEnabled && lock.isUnlocked && !lock.needsUnlock)
    }

    @Test func cannotEnableWithoutPasscode() async {
        let auth = FakeAuth(); auth.available = false
        let (lock, _) = make(auth)
        #expect(await lock.setEnabled(true) == .unavailable)
        #expect(!lock.isEnabled && auth.calls == 0)
    }

    @Test func backgroundLocksAndUnlockNeedsAuth() async {
        let auth = FakeAuth()
        let (lock, _) = make(auth)
        _ = await lock.setEnabled(true)
        lock.scenePhaseChanged(.inactive)
        #expect(!lock.needsUnlock)                                   // «неактивно» не закрывает: это шторка уведомлений, Face ID-диалог
        lock.scenePhaseChanged(.background)
        #expect(lock.needsUnlock)
        auth.result = false
        #expect(await lock.unlock() == false && lock.needsUnlock)
        auth.result = true
        #expect(await lock.unlock() && !lock.needsUnlock)
    }

    @Test func turningOffAlsoNeedsAuthentication() async {
        let auth = FakeAuth()
        let (lock, _) = make(auth)
        _ = await lock.setEnabled(true)
        auth.result = false
        #expect(await lock.setEnabled(false) == .cancelled && lock.isEnabled)
        auth.result = true
        #expect(await lock.setEnabled(false) == .done && !lock.isEnabled)
    }
}
