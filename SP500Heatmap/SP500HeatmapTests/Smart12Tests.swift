import Foundation
import Testing
@testable import SP500Heatmap

private func company(_ t: String, name: String = "", cap: Double = 1) -> Company {
    Company(ticker: t, name: name.isEmpty ? t : name, marketCap: cap, description: nil, peRatio: nil, volume: nil)
}

struct SmartMoneyParsingTests {
    @Test func parsesContractExample() throws {
        let json = """
        {"as_of":"2026-12-09","days":30,"items":{"AAPL":{"insider_buy_usd":120000,"insider_sell_usd":0,"insider_buyers":2,"insider_sellers":0,"congress_buys":1,"congress_sells":0,"guru_holders":12,"guru_added":3,"guru_reduced":1,"score":0.62},
        "MSFT":{"insider_buy_usd":0,"insider_sell_usd":5000000,"insider_buyers":0,"insider_sellers":4,"congress_buys":0,"congress_sells":2,"guru_holders":9,"guru_added":0,"guru_reduced":2,"score":-0.4},
        "XOM":{"score":null}}}
        """
        let r = try JSONDecoder().decode(SmartMoneyResponse.self, from: Data(json.utf8))
        #expect(r.asOf == "2026-12-09")
        #expect(r.days == 30)
        #expect(r.items["AAPL"]?.score == 0.62)
        #expect(r.items["AAPL"]?.insiderBuyers == 2)
        #expect(r.items["AAPL"]?.hasInsiderBuys == true)
        #expect(r.items["MSFT"]?.score == -0.4)
        #expect(r.items["MSFT"]?.hasInsiderBuys == false)
        #expect(r.items["XOM"]?.score == nil)          // нет данных → серый
        #expect(r.items["NOPE"] == nil)
    }

    @Test func tolerantToMissingAndFloatCounts() throws {
        let json = #"{"items":{"A":{"insider_buyers":2.0,"score":1}}}"#
        let r = try JSONDecoder().decode(SmartMoneyResponse.self, from: Data(json.utf8))
        #expect(r.items["A"]?.insiderBuyers == 2)
        #expect(r.items["A"]?.score == 1)
        let empty = try JSONDecoder().decode(SmartMoneyResponse.self, from: Data("{}".utf8))
        #expect(empty.items.isEmpty)
    }

    @Test func parsesTransactions() throws {
        let json = """
        {"ticker":"AAPL","transactions":[
         {"date":"2026-12-01","who":"Jane Doe","role":"CFO","source":"insider","type":"buy","shares":1000,"value_usd":190000.5,"url":"https://www.sec.gov/x"},
         {"date":"2026-11-20","who":"Rep. X","role":null,"source":"congress","type":"sell","shares":null,"value_usd":15000,"url":"javascript:alert(1)"}]}
        """
        let r = try JSONDecoder().decode(SmartTransactionsResponse.self, from: Data(json.utf8))
        #expect(r.ticker == "AAPL")
        #expect(r.transactions.count == 2)
        #expect(r.transactions[0].isBuy)
        #expect(r.transactions[0].valueUSD == 190000.5)
        #expect(r.transactions[0].sourceURL?.host == "www.sec.gov")
        #expect(!r.transactions[1].isBuy)
        #expect(r.transactions[1].role == nil)
        #expect(r.transactions[1].sourceURL == nil)      // только http(s)
    }
}

@MainActor
struct SmartMoneyColorTests {
    @Test func scoreScaleIsClamped() {
        #expect(ColorMetric.smartMoney.score(0.5) == 0.5)
        #expect(ColorMetric.smartMoney.score(3) == 1)
        #expect(ColorMetric.smartMoney.score(-3) == -1)
        #expect(ColorMetric.smartMoney.score(nil) == nil)
    }

    @Test func colorsDiffer() {
        let buy = ColorMetric.smartMoney.color(1)
        let sell = ColorMetric.smartMoney.color(-1)
        let none = ColorMetric.smartMoney.color(nil)
        #expect(buy != sell)
        #expect(buy != none)
        #expect(sell != none)
        #expect(ColorMetric.smartMoney.color(0) != buy)
    }

    @Test func labelsAreSigned() {
        #expect(ColorMetric.smartScoreLabel(0.5).hasPrefix("+"))
        #expect(!ColorMetric.smartScoreLabel(-0.5).hasPrefix("+"))
        #expect(!ColorMetric.smartScoreLabel(0).hasPrefix("+"))
    }

    @Test func menuOnlyForUSIndices() {
        #expect(MetricStore.shared.available(for: "sp500").contains(.smartMoney))
        #expect(!MetricStore.shared.available(for: "ibex35").contains(.smartMoney))
        #expect(!MetricStore.shared.available(for: "crypto50").contains(.smartMoney))
    }

    @Test func aggregateWeightsByCap() async {
        let shared = SmartMoneyStore.shared
        let oldFetcher = shared.fetcher, oldDays = shared.days
        defer { shared.fetcher = oldFetcher; shared.days = oldDays; DiskCache.remove(key: "smart_smt_agg|30") }
        shared.days = 30
        shared.fetcher = { _, days in
            SmartMoneyResponse(asOf: nil, days: days, items: [
                "BIG": { var i = SmartMoneyItem(); i.score = 1; return i }(),
                "SMALL": { var i = SmartMoneyItem(); i.score = -1; return i }(),
            ])
        }
        await shared.load(index: "smt_agg", force: true)
        let companies = [company("BIG", cap: 300), company("SMALL", cap: 100), company("NONE", cap: 1000)]
        // (300·1 + 100·(−1)) / 400 = 0,5; компания без данных в среднее не входит.
        let v = MetricStore.shared.aggregate(.smartMoney, companies: companies, index: "smt_agg")
        #expect(v != nil && abs(v! - 0.5) < 1e-9)
        #expect(MetricStore.shared.aggregate(.smartMoney, companies: [company("NONE")], index: "smt_agg") == nil)
        #expect(MetricStore.shared.value(.smartMoney, ticker: "BIG", index: "smt_agg") == 1)
    }
}

@MainActor
struct SmartMoneyStoreTests {
    @Test func loadsAndExposesScore() async {
        let store = SmartMoneyStore()
        store.days = 30
        store.fetcher = { index, days in
            SmartMoneyResponse(asOf: "2026-12-09", days: days, items: ["AAPL": { var i = SmartMoneyItem(); i.score = 0.7; i.insiderBuyers = 1; return i }()])
        }
        await store.load(index: "smt_test_a", force: true)
        #expect(store.score(ticker: "AAPL", index: "smt_test_a") == 0.7)
        #expect(store.item(ticker: "AAPL", index: "smt_test_a")?.hasInsiderBuys == true)
        #expect(store.score(ticker: "MSFT", index: "smt_test_a") == nil)
        #expect(store.state(index: "smt_test_a") == .idle)
        #expect(store.asOf(index: "smt_test_a") == "2026-12-09")
        DiskCache.remove(key: "smart_smt_test_a|30")
    }

    @Test func fallsBackToDiskCacheWhenOffline() async {
        let key = "smt_test_b"
        let cached = SmartMoneyResponse(asOf: "2026-12-01", days: 30, items: ["AAPL": { var i = SmartMoneyItem(); i.score = -0.2; return i }()])
        DiskCache.save(cached, key: "smart_\(key)|30")
        let store = SmartMoneyStore()
        store.days = 30
        struct Offline: Error {}
        store.fetcher = { _, _ in throw URLError(.notConnectedToInternet) }
        await store.load(index: key, force: true)
        #expect(store.score(ticker: "AAPL", index: key) == -0.2)
        #expect(store.state(index: key) == .idle)
        DiskCache.remove(key: "smart_\(key)|30")
    }

    @Test func daysSwitchKeepsSeparateData() async {
        let store = SmartMoneyStore()
        store.fetcher = { _, days in
            SmartMoneyResponse(asOf: nil, days: days, items: ["A": { var i = SmartMoneyItem(); i.score = days == 30 ? 0.1 : 0.9; return i }()])
        }
        store.days = 30
        await store.load(index: "smt_test_c", force: true)
        store.days = 90
        await store.load(index: "smt_test_c", force: true)
        #expect(store.score(ticker: "A", index: "smt_test_c") == 0.9)
        store.days = 30
        #expect(store.score(ticker: "A", index: "smt_test_c") == 0.1)
        store.days = 7                 // недопустимое значение возвращается к 30
        #expect(store.days == 30)
        DiskCache.remove(key: "smart_smt_test_c|30"); DiskCache.remove(key: "smart_smt_test_c|90")
    }
}

struct EventsTests {
    @Test func parsesEvents() throws {
        let json = #"[{"ticker":"AAPL","date":"2026-12-12","kind":"earnings","detail":"After close"},{"ticker":"MSFT","date":"2026-12-20","kind":"ex_dividend"},{"ticker":"X","date":"2026-12-30","kind":"something_new"}]"#
        let list = try JSONDecoder().decode([MarketEvent].self, from: Data(json.utf8))
        #expect(list.count == 3)
        #expect(list[0].eventKind == .earnings)
        #expect(list[0].detail == "After close")
        #expect(list[1].eventKind == .exDividend)
        #expect(list[1].detail == nil)
        #expect(list[2].eventKind == nil)           // неизвестный тип не ломает разбор
    }

    @Test func daysAwayAndUpcoming() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15))!
        #expect(MarketEvent(ticker: "A", date: "2026-12-10", kind: "earnings").daysAway(from: today, calendar: cal) == 0)
        #expect(MarketEvent(ticker: "A", date: "2026-12-11", kind: "earnings").daysAway(from: today, calendar: cal) == 1)
        #expect(MarketEvent(ticker: "A", date: "2026-12-09", kind: "earnings").daysAway(from: today, calendar: cal) == -1)
        #expect(MarketEvent(ticker: "A", date: "garbage", kind: "earnings").daysAway(from: today, calendar: cal) == nil)
        let sorted = EventsStore.upcoming([
            MarketEvent(ticker: "B", date: "2099-01-02", kind: "earnings"),
            MarketEvent(ticker: "A", date: "2000-01-01", kind: "earnings"),
            MarketEvent(ticker: "C", date: "2099-01-01", kind: "high52"),
        ])
        #expect(sorted.map(\.ticker) == ["C", "B"])
    }

    @Test func ruleTypesMatchServerContract() {
        #expect(EventAlertPrefs.ruleKinds.map(\.rawValue) == ["earnings", "ex_dividend", "high52", "low52", "insider_buy"])
    }

    @Test func rulesRespectSwitches() {
        let d = UserDefaults(suiteName: "smart12.tests.rules")!
        d.removePersistentDomain(forName: "smart12.tests.rules")
        let items = [(ticker: "AAPL", indexId: "sp500"), (ticker: "SAN.MC", indexId: "ibex35"), (ticker: "AAPL", indexId: "sp500")]
        // Всё выключено по умолчанию.
        #expect(EventAlertPrefs.rules(items: items, defaults: d).isEmpty)
        // Типы включены, но общий выключатель нет — правил нет.
        d.set(true, forKey: EventAlertPrefs.key(.earnings))
        #expect(EventAlertPrefs.rules(items: items, defaults: d).isEmpty)
        d.set(true, forKey: EventAlertPrefs.masterKey)
        d.set(true, forKey: EventAlertPrefs.key(.insiderBuy))
        let rules = EventAlertPrefs.rules(items: items, defaults: d)
        #expect(rules.count == 4)                       // 2 бумаги × 2 типа, повтор AAPL убран
        #expect(rules.contains { ($0["id"] as? String) == "ev-earnings-AAPL" && ($0["type"] as? String) == "earnings" && ($0["indexId"] as? String) == "sp500" })
        #expect(rules.contains { ($0["type"] as? String) == "insider_buy" && ($0["ticker"] as? String) == "SAN.MC" })
        // Общий выключатель гасит всё.
        d.set(false, forKey: EventAlertPrefs.masterKey)
        #expect(EventAlertPrefs.rules(items: items, defaults: d).isEmpty)
        d.removePersistentDomain(forName: "smart12.tests.rules")
    }

    @Test func rulesAreCapped() {
        let d = UserDefaults(suiteName: "smart12.tests.cap")!
        d.removePersistentDomain(forName: "smart12.tests.cap")
        d.set(true, forKey: EventAlertPrefs.masterKey)
        d.set(true, forKey: EventAlertPrefs.key(.high52))
        let items = (0..<200).map { (ticker: "T\($0)", indexId: "sp500") }
        #expect(EventAlertPrefs.rules(items: items, defaults: d).count == EventAlertPrefs.maxTickers)
        d.removePersistentDomain(forName: "smart12.tests.cap")
    }
}

struct IndexListTests {
    private let rows = [
        IndexListRow(company: company("AAA", name: "Zeta Corp", cap: 100), change: 1.5, pe: 20, dividend: 2),
        IndexListRow(company: company("BBB", name: "alpha Inc", cap: 300), change: -2, pe: nil, dividend: nil),
        IndexListRow(company: company("CCC", name: "Émile SA", cap: 200), change: nil, pe: 10, dividend: 4),
    ]

    @Test func sortsByChangeNilLast() {
        #expect(IndexListLogic.sort(rows, by: .change, ascending: false).map(\.id) == ["AAA", "BBB", "CCC"])
        #expect(IndexListLogic.sort(rows, by: .change, ascending: true).map(\.id) == ["BBB", "AAA", "CCC"])
    }

    @Test func sortsByCapPeDividendName() {
        #expect(IndexListLogic.sort(rows, by: .cap, ascending: false).map(\.id) == ["BBB", "CCC", "AAA"])
        #expect(IndexListLogic.sort(rows, by: .pe, ascending: true).map(\.id) == ["CCC", "AAA", "BBB"])
        #expect(IndexListLogic.sort(rows, by: .pe, ascending: false).map(\.id) == ["AAA", "CCC", "BBB"])
        #expect(IndexListLogic.sort(rows, by: .dividend, ascending: false).map(\.id) == ["CCC", "AAA", "BBB"])
        #expect(IndexListLogic.sort(rows, by: .name, ascending: true).map(\.id) == ["BBB", "CCC", "AAA"])
    }

    @Test func searchesTickerAndNameIgnoringCaseAndAccents() {
        #expect(IndexListLogic.filter(rows, query: "alpha").map(\.id) == ["BBB"])
        #expect(IndexListLogic.filter(rows, query: "ccc").map(\.id) == ["CCC"])
        #expect(IndexListLogic.filter(rows, query: "emile").map(\.id) == ["CCC"])
        #expect(IndexListLogic.filter(rows, query: "  ").count == 3)
        #expect(IndexListLogic.filter(rows, query: "zzz").isEmpty)
    }
}

struct OfflineCacheTests {
    @Test func diskCacheRoundTrip() {
        let key = "smt_test_roundtrip"
        let value = [Sector(id: "s", name: "Tech", subsectors: [Subsector(id: "u", name: "Soft", companies: [company("AAPL", cap: 5)])])]
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        DiskCache.save(value, key: key, date: when)
        let loaded = DiskCache.load([Sector].self, key: key)
        #expect(loaded?.savedAt == when)
        #expect(loaded?.value.first?.subsectors.first?.companies.first?.ticker == "AAPL")
        DiskCache.remove(key: key)
        #expect(DiskCache.load([Sector].self, key: key) == nil)
    }

    @Test func missingOrCorruptCacheIsNil() throws {
        #expect(DiskCache.load([Sector].self, key: "smt_test_missing") == nil)
        let key = "smt_test_corrupt"
        DiskCache.save(["x"], key: key)
        #expect(DiskCache.load([Sector].self, key: key) == nil)     // другой тип — не падаем
        DiskCache.remove(key: key)
    }

    @Test func worldOverviewSurvivesRoundTrip() throws {
        let json = #"{"asOf":"2026-12-09","regions":[{"id":"americas","indices":[{"id":"sp500","name":"S&P 500","country":"US","capUSD":5e13,"changes":{"1d":0.5,"7d":null}}]}]}"#
        let w = try JSONDecoder().decode(WorldOverview.self, from: Data(json.utf8))
        DiskCache.save(w, key: "smt_test_world")
        let back = DiskCache.load(WorldOverview.self, key: "smt_test_world")?.value
        #expect(back?.regions.first?.indices.first?.id == "sp500")
        #expect(back?.regions.first?.indices.first?.change(for: "1d") == 0.5)
        #expect(back?.regions.first?.indices.first?.change(for: "7d") == nil)
        DiskCache.remove(key: "smt_test_world")
    }

    @Test func bundledSnapshotIsValid() {
        let snap = BundledSnapshot.load(index: "sp500", bundle: Bundle(for: IndexStore.self))
        #expect(snap != nil)
        let companies = snap?.hierarchy.flatMap { $0.subsectors.flatMap(\.companies) } ?? []
        #expect(companies.count >= 400)
        #expect(!(snap?.performance.isEmpty ?? true))
        #expect(snap?.date != nil)
        #expect(BundledSnapshot.load(index: "ibex35", bundle: Bundle(for: IndexStore.self)) == nil)
    }
}
