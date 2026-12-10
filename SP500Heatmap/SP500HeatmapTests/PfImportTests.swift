import Testing
import Foundation
@testable import SP500Heatmap

/// Разбор выгрузок брокеров, числа, даты, сопоставление тикеров, дубли.
struct PfImportTests {
    typealias F = PfImportFixtures

    private func parse(_ text: String) -> (id: String, draft: PfImportDraft)? {
        let table = PfTable(text: text)
        guard let p = PfImporters.detect(table) else { return nil }
        return (p.id, p.parse(table))
    }

    // MARK: низкий уровень

    @Test func numbersInDifferentLocales() {
        #expect(PfNumber.parse("1,234.56") == 1234.56)
        #expect(PfNumber.parse("1.234,56") == 1234.56)
        #expect(PfNumber.parse("$1,805.00") == 1805)
        #expect(PfNumber.parse("-$2,551.00") == -2551)
        #expect(PfNumber.parse("($0.32)") == -0.32)
        #expect(PfNumber.parse("USD 145.20") == 145.2)
        #expect(PfNumber.parse("98,52") == 98.52)
        #expect(PfNumber.parse("1,0869") == 1.0869)
        #expect(PfNumber.parse("1,234", decimal: ",") == 1.234)
        #expect(PfNumber.parse("1,234", decimal: ".") == 1234)
        #expect(PfNumber.parse("1,234,567") == 1234567)
        #expect(PfNumber.parse("\u{2212}4") == -4)
        #expect(PfNumber.parse("") == nil)
        #expect(PfNumber.parse("abc") == nil)
        #expect(PfNumber.currency(in: "USD 145.20") == "USD")
        #expect(PfNumber.currency(in: "12,50 EUR") == "EUR")
    }

    @Test func datesInDifferentFormats() {
        #expect(PfDates.day("2024-03-05T14:22:10.123Z") == "2024-03-05")
        #expect(PfDates.day("20240305") == "2024-03-05")
        #expect(PfDates.day("05-03-2024") == "2024-03-05")
        #expect(PfDates.day("05.03.2024 14:30") == "2024-03-05")
        #expect(PfDates.day("03/15/2024") == "2024-03-15")
        #expect(PfDates.day("03/04/2024", order: .monthFirst) == "2024-03-04")
        #expect(PfDates.day("03/04/2024", order: .dayFirst) == "2024-04-03")
        #expect(PfDates.day("03/15/2024 as of 03/14/2024", order: .monthFirst) == "2024-03-14")
        #expect(PfDates.day("31/02/2024") == nil)
        #expect(PfDates.day("hello") == nil)
        #expect(PfDates.inferOrder(["13/01/2024", "02/03/2024"]) == .dayFirst)
        #expect(PfDates.inferOrder(["01/13/2024"]) == .monthFirst)
    }

    @Test func csvReaderHandlesQuotesDelimitersAndBOM() {
        let rows = PfCSVReader.rows("\u{FEFF}a;b;c\r\n\"x;1\";\"he said \"\"hi\"\"\";3\n\n\"multi\nline\";2;\n")
        #expect(rows == [["a", "b", "c"], ["x;1", "he said \"hi\"", "3"], ["multi\nline", "2", ""]])
        #expect(PfCSVReader.rows("a\tb\n1\t2") == [["a", "b"], ["1", "2"]])
        #expect(PfCSVReader.rows("a,b\n1,2") == [["a", "b"], ["1", "2"]])
    }

    // MARK: брокеры

    @Test func detectsEveryFormat() {
        let cases: [(String, String)] = [
            (F.ibkrActivity, "ibkr"), (F.ibkrFlex, "ibkr"), (F.tradeRepublic, "traderepublic"), (F.degiroTransactions, "degiro"),
            (F.degiroAccount, "degiro"), (F.etoroClosed, "etoro"), (F.revolut, "revolut"), (F.xtb, "xtb"),
            (F.schwab, "schwab"), (F.fidelity, "fidelity"), (F.robinhood, "robinhood"), (F.yahoo, "yahoo")
        ]
        for (text, id) in cases { #expect(parse(text)?.id == id, "expected \(id)") }
        #expect(parse(F.generic) == nil)
        #expect(parse("just,some,table\n1,2,3") == nil)
    }

    @Test func ibkrActivityTradesDividendsAndTax() throws {
        let d = try #require(parse(F.ibkrActivity)).draft
        #expect(d.rows.count == 4)
        let buy = d.rows[0]
        #expect(buy.type == .buy && buy.symbol == "AAPL" && buy.day == "2024-03-05" && buy.quantity == 10 && buy.price == 180.5)
        #expect(buy.fee == 1 && buy.currency == "USD")
        #expect(d.rows[1].type == .sell && d.rows[1].quantity == 4)
        #expect(d.rows[2].symbol == "SAP" && d.rows[2].quantity == 1000 && d.rows[2].currency == "EUR" && d.rows[2].fee == 12.5)
        let div = d.rows[3]
        #expect(div.type == .dividend && div.isin == "US0378331005" && div.symbol == "AAPL")
        #expect(div.quantity == 6 && div.price == 0.25 && abs(div.tax - 0.23) < 1e-9)
        #expect(d.skipped.count == 1)                                // опцион
    }

    @Test func ibkrFlex() throws {
        let d = try #require(parse(F.ibkrFlex)).draft
        #expect(d.rows.count == 2)
        #expect(d.rows[0].type == .buy && d.rows[0].day == "2024-03-06" && d.rows[0].isin == "US5949181045" && d.rows[0].ref == "ibkr:778899")
        #expect(d.rows[1].type == .sell && d.rows[1].quantity == 2 && d.rows[1].fee == 1)
        #expect(d.skipped.count == 1)
    }

    @Test func tradeRepublic() throws {
        let d = try #require(parse(F.tradeRepublic)).draft
        #expect(d.rows.count == 3 && d.skipped.count == 1)
        #expect(d.rows[0].type == .buy && d.rows[0].isin == "US0378331005" && d.rows[0].quantity == 2.5 && d.rows[0].price == 175.2)
        #expect(d.rows[0].fee == 1 && d.rows[0].currency == "EUR" && d.rows[0].ref == "tr:tr-0001")
        #expect(d.rows[1].type == .sell && d.rows[1].quantity == 1 && d.rows[1].tax == 0.5)
        let div = d.rows[2]
        #expect(div.type == .dividend && div.quantity == 1.5 && abs(div.price - 0.2) < 1e-9 && abs(div.tax - 0.04) < 1e-9)
    }

    @Test func degiroTransactionsConvertFeeAndSigns() throws {
        let d = try #require(parse(F.degiroTransactions)).draft
        #expect(d.rows.count == 3)
        #expect(d.rows[0].type == .buy && d.rows[0].isin == "IE00B4L5Y983" && d.rows[0].price == 98.52 && d.rows[0].currency == "EUR")
        #expect(d.rows[0].day == "2024-03-15" && d.rows[0].ref == "dg:ord-001")
        #expect(d.rows[1].currency == "USD" && abs(d.rows[1].fee - 1.0869) < 1e-9)       // 1 EUR комиссии = 1,0869 USD
        #expect(d.rows[2].type == .sell && d.rows[2].quantity == 2)
    }

    @Test func degiroAccountDividends() throws {
        let d = try #require(parse(F.degiroAccount)).draft
        #expect(d.rows.count == 1)
        #expect(d.rows[0].type == .dividend && d.rows[0].price == 1.5 && d.rows[0].currency == "USD" && abs(d.rows[0].tax - 0.23) < 1e-9)
    }

    @Test func etoroClosedPositionsBecomeBuyAndSell() throws {
        let d = try #require(parse(F.etoroClosed)).draft
        #expect(d.rows.count == 4)                                   // два закрытых; позиция с плечом пропущена
        #expect(d.rows[0].type == .buy && d.rows[0].symbol == "NVDA" && d.rows[0].day == "2024-02-05" && d.rows[0].price == 500)
        #expect(d.rows[1].type == .sell && d.rows[1].day == "2024-03-20" && d.rows[1].price == 575 && d.rows[1].quantity == 2)
        #expect(d.rows[2].symbol == "" && d.rows[2].name == "Tesla Motors")
        #expect(d.defaultCurrency == "USD" && d.skipped.count == 1)
    }

    @Test func revolut() throws {
        let d = try #require(parse(F.revolut)).draft
        #expect(d.rows.count == 3 && d.skipped.count == 1)
        #expect(d.rows[0].price == 190.5 && d.rows[0].quantity == 2 && d.rows[0].currency == "USD" && d.rows[0].day == "2024-03-05")
        #expect(d.rows[1].type == .sell)
        #expect(d.rows[2].type == .dividend && d.rows[2].symbol == "KO" && d.rows[2].price == 0.8 && d.rows[2].quantity == 1)
    }

    @Test func xtb() throws {
        let d = try #require(parse(F.xtb)).draft
        #expect(d.rows.count == 4)
        #expect(d.rows[0].symbol == "SAN.MC" && d.rows[0].quantity == 100 && d.rows[0].price == 3.85 && d.rows[0].day == "2024-03-05")
        #expect(d.rows[1].symbol == "AAPL" && d.rows[1].quantity == 1.5 && d.rows[1].price == 170.2)
        #expect(d.rows[2].type == .sell && d.rows[2].quantity == 40)
        #expect(d.rows[3].type == .dividend && d.rows[3].price == 0.25 && abs(d.rows[3].tax - 0.06) < 1e-9)
        #expect(PfXTBParser.ourSymbol("SAP.DE") == "SAP.DE" && PfXTBParser.ourSymbol("VOD.UK") == "VOD.L" && PfXTBParser.ourSymbol("AAPL.US") == "AAPL")
    }

    @Test func schwabUsesAsOfDateAndSkipsOptions() throws {
        let d = try #require(parse(F.schwab)).draft
        #expect(d.rows.count == 3)
        #expect(d.rows[0].day == "2024-03-14" && d.rows[0].price == 255.1 && d.rows[0].quantity == 10)
        #expect(d.rows[1].type == .sell && d.rows[1].fee == 0.05)
        #expect(d.rows[2].type == .dividend && d.rows[2].price == 4.2 && abs(d.rows[2].tax - 0.63) < 1e-9)
        #expect(d.defaultCurrency == "USD" && d.skipped.count == 1)
    }

    @Test func fidelitySkipsPreambleAndFooter() throws {
        let d = try #require(parse(F.fidelity)).draft
        #expect(d.rows.count == 3)
        #expect(d.rows[0].type == .buy && d.rows[0].symbol == "AAPL" && d.rows[0].price == 172.5 && d.rows[0].day == "2024-03-15")
        #expect(d.rows[1].type == .sell && d.rows[1].quantity == 3 && abs(d.rows[1].fee - 0.03) < 1e-9)
        #expect(d.rows[2].type == .dividend && d.rows[2].price == 2.4 && abs(d.rows[2].tax - 0.36) < 1e-9)
    }

    @Test func robinhoodParenthesisAndCodes() throws {
        let d = try #require(parse(F.robinhood)).draft
        #expect(d.rows.count == 3)
        #expect(d.rows[0].day == "2024-03-05" && d.rows[0].price == 180.25 && d.rows[0].quantity == 10)
        #expect(d.rows[1].type == .sell)
        #expect(d.rows[2].type == .dividend && d.rows[2].price == 2.1 && abs(d.rows[2].tax - 0.32) < 1e-9)
    }

    @Test func yahooSkipsWatchlistRows() throws {
        let d = try #require(parse(F.yahoo)).draft
        #expect(d.rows.count == 2 && d.skipped.count == 1)
        #expect(d.rows[0].symbol == "AAPL" && d.rows[0].day == "2024-01-05" && d.rows[0].price == 180.1 && d.rows[0].fee == 1.5)
        #expect(d.rows[1].symbol == "SAN.MC" && d.rows[1].quantity == 200)
    }

    @Test func genericMappingGuessedFromSpanishHeader() {
        let table = PfTable(text: F.generic)
        let m = PfColumnMapping.guess(headerRow: table.rows[0])
        #expect(m.isUsable)
        #expect(m.date == 0 && m.type == 1 && m.symbol == 2 && m.quantity == 3 && m.price == 4 && m.currency == 5 && m.fee == 6)
        let d = PfGenericParser.parse(table, mapping: m)
        #expect(d.rows.count == 3)
        #expect(d.rows[0].type == .buy && d.rows[0].day == "2024-03-15" && d.rows[0].price == 3.85 && d.rows[0].fee == 1.5 && d.rows[0].currency == "EUR")
        #expect(d.rows[1].type == .sell && d.rows[2].type == .dividend)
    }

    @Test func genericWithoutTypeColumnUsesSignAndTotal() {
        let text = "date,ticker,qty,total\n2024-01-02,AAPL,2,360\n2024-01-03,AAPL,-1,185\n"
        let table = PfTable(text: text)
        let m = PfColumnMapping.guess(headerRow: table.rows[0])
        let d = PfGenericParser.parse(table, mapping: m)
        #expect(d.rows.count == 2)
        #expect(d.rows[0].type == .buy && d.rows[0].price == 180)
        #expect(d.rows[1].type == .sell && d.rows[1].quantity == 1 && d.rows[1].price == 185)
    }

    // MARK: тикеры

    @Test func resolverMatchesSymbolNameAndLearned() {
        let cat = F.catalog
        func r(_ s: String = "", _ isin: String = "", _ n: String = "", _ learned: [String: String] = [:]) -> PfResolved? {
            PfTickerResolver.resolve(symbol: s, isin: isin, name: n, catalog: cat, learned: learned)
        }
        #expect(r("AAPL")?.ticker == "AAPL" && r("aapl")?.verified == true)
        #expect(r("BRK.B")?.ticker == "BRK-B")
        #expect(r("SAN")?.ticker == "SAN.MC")
        #expect(r("", "US0378331005", "APPLE INC")?.ticker == "AAPL")
        #expect(r("", "", "Tesla Motors")?.ticker == "TSLA")
        #expect(r("", "DE0007164600", "SAP SE")?.ticker == "SAP.DE")
        #expect(r("", "IE00B4L5Y983", "ISHARES CORE MSCI WORLD UCITS ETF") == nil)          // нет в каталоге — выберет вручную
        #expect(r("", "IE00B4L5Y983", "ISHARES CORE MSCI WORLD", ["IE00B4L5Y983": "IWDA.AS"])?.ticker == "IWDA.AS")
        #expect(r("ZZZ")?.verified == false)                                                  // напечатанный тикер вне каталога
        #expect(PfTickerResolver.currency(forSymbol: "SAN.MC") == "EUR" && PfTickerResolver.currency(forSymbol: "VOD.L") == "GBP")
        #expect(PfTickerResolver.currency(forSymbol: "AAPL") == nil)
    }

    // MARK: план и дубли

    private func plan(_ text: String, existing: [MyPortfolio.Transaction] = [], fallback: String = "EUR",
                      manual: [String: PfResolved] = [:]) -> [PfPlannedRow] {
        let d = parse(text)!.draft
        return PfImportPlanner.plan(draft: d, existing: existing, catalog: F.catalog, learned: [:], fallbackCurrency: fallback, manual: manual)
    }

    @Test func planResolvesTickersAndCurrencies() {
        let rows = plan(F.tradeRepublic)
        #expect(rows.map(\.status) == [.ready, .ready, .ready])
        #expect(rows[0].transaction?.ticker == "AAPL" && rows[0].transaction?.indexId == "sp500" && rows[0].currency == "EUR")
        let yahoo = plan(F.yahoo, fallback: "USD")
        #expect(yahoo[0].currency == "USD" && yahoo[1].currency == "EUR")                     // SAN.MC → EUR по суффиксу
        #expect(plan(F.schwab)[0].currency == "USD")                                          // валюта по умолчанию формата
    }

    @Test func planNeedsTickerThenManualPickWorks() {
        let rows = plan(F.degiroTransactions)
        #expect(rows[0].status == .needsTicker && rows[1].status == .ready)
        let pick = PfResolved(ticker: "IWDA.AS", indexId: "", name: "iShares", verified: false)
        let again = plan(F.degiroTransactions, manual: [rows[0].id: pick])
        #expect(again[0].status == .ready && again[0].transaction?.ticker == "IWDA.AS")
    }

    @Test func reimportingSameFileCreatesNoDuplicates() {
        let first = plan(F.tradeRepublic)
        let saved = first.compactMap(\.transaction)
        #expect(saved.count == 3)
        let second = plan(F.tradeRepublic, existing: saved)
        #expect(second.allSatisfy { $0.status == .duplicate })
        // Другой файл (Yahoo) с теми же сделками по подписи без номера — тоже дубль.
        let manual = MyPortfolio.Transaction(ticker: "AAPL", indexId: "sp500", type: .buy, date: PfDay.date("2024-01-05")!, quantity: 10, price: 180.1, currency: "USD")
        let y = plan(F.yahoo, existing: [manual], fallback: "USD")
        #expect(y[0].status == .duplicate && y[1].status == .ready)
    }

    @Test func identicalRowsInsideFileAreKeptButMatchedAgainstExistingCount() {
        let text = "date,ticker,qty,price\n2024-01-02,AAPL,1,100\n2024-01-02,AAPL,1,100\n2024-01-02,AAPL,1,100\n"
        let table = PfTable(text: text)
        let d = PfGenericParser.parse(table, mapping: PfColumnMapping.guess(headerRow: table.rows[0]))
        let one = MyPortfolio.Transaction(ticker: "AAPL", indexId: "", type: .buy, date: PfDay.date("2024-01-02")!, quantity: 1, price: 100, currency: "USD")
        let rows = PfImportPlanner.plan(draft: d, existing: [one], catalog: F.catalog, learned: [:], fallbackCurrency: "USD")
        #expect(rows.map(\.status) == [.duplicate, .ready, .ready])
    }

    @Test func invalidRowsAreFlagged() {
        var d = PfImportDraft(brokerId: "x")
        d.rows = [PfImportRow(line: 2, type: .buy, day: "2024-01-01", symbol: "AAPL", quantity: 0, price: 1)]
        let rows = PfImportPlanner.plan(draft: d, existing: [], catalog: F.catalog, learned: [:], fallbackCurrency: "USD")
        if case .invalid = rows[0].status {} else { Issue.record("expected invalid") }
    }

    @Test func importedTransactionsFlowIntoCalculation() {
        let txns = plan(F.revolut, fallback: "USD").compactMap(\.transaction)
        let r = PfCalc.compute(transactions: txns, base: .USD, fx: PfFX(), quotes: [:], meta: [:])
        #expect(abs(r.summary.invested - 381) < 1e-9)
        #expect(abs(r.summary.dividends - 0.8) < 1e-9)
        #expect(abs(r.summary.realized - (200.25 - 190.5)) < 1e-9)
    }
}
