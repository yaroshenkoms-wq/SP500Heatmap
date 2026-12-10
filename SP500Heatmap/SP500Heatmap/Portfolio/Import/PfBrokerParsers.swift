import Foundation

// Разборщики выгрузок брокеров. Названия колонок и примеры значений — по публичным описаниям форматов;
// каждый формат покрыт тестом на выдуманной выгрузке (PfImportFixtures). Если брокер поменяет формат,
// пользователь всегда может выбрать «Другой формат» и сопоставить колонки вручную.

private func absOr0(_ v: Double?) -> Double { abs(v ?? 0) }

/// Добавляет удержанный налог к дивиденду с тем же ключом (тикер|день), если у того налога ещё нет.
private func attachTax(_ rows: inout [PfImportRow], taxes: [(key: String, amount: Double)], keyOf: (PfImportRow) -> String) {
    for t in taxes {
        if let i = rows.firstIndex(where: { $0.type == .dividend && keyOf($0) == t.key && $0.tax == 0 }) {
            rows[i].tax = abs(t.amount)
        }
    }
}

// MARK: Interactive Brokers

enum PfIBKRParser: PfBrokerParser {
    static let id = "ibkr"
    static let title = "Interactive Brokers"

    static func score(_ t: PfTable) -> Int {
        if t.rows.contains(where: { $0.count > 6 && $0[0] == "Trades" && $0[1] == "Header" }) { return 100 }
        if let h = t.headerIndex(needs: ["symbol", "tradeprice"]), t.rows[h].count > 5 { return 90 }
        return 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        if t.rows.contains(where: { $0.count > 1 && $0[1] == "Header" }) { return parseActivity(t) }
        return parseFlex(t)
    }

    /// «Activity Statement» (CSV с разделами Trades / Dividends / Withholding Tax).
    private static func parseActivity(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id)
        var headers: [String: PfHeader] = [:]
        var taxes: [(key: String, amount: Double)] = []
        for (n, r) in t.rows.enumerated() where r.count > 2 {
            let section = r[0]
            if r[1] == "Header" { headers[section] = PfHeader(Array(r.dropFirst(2))); continue }
            guard r[1] == "Data", let h = headers[section] else { continue }
            let f = Array(r.dropFirst(2))
            switch section {
            case "Trades":
                guard f[safe: h.col("datadiscriminator")] == "Order" || h.col("datadiscriminator") == nil else { continue }
                let cat = f[safe: h.col("asset category")]
                guard cat.isEmpty || cat == "Stocks" || cat == "ETFs" || cat == "Equity" else {
                    draft.skipped.append((n + 1, "asset: \(cat)")); continue
                }
                let qty = PfNumber.parse(f[safe: h.col("quantity")], decimal: ".")
                guard let qty, qty != 0, let price = PfNumber.parse(f[safe: h.col("t. price")], decimal: "."),
                      let day = PfDates.day(f[safe: h.col("date/time")], order: .dayFirst) else { draft.skipped.append((n + 1, "unreadable")); continue }
                draft.rows.append(PfImportRow(line: n + 1, type: qty > 0 ? .buy : .sell, day: day,
                                              symbol: f[safe: h.col("symbol")], quantity: abs(qty), price: price,
                                              currency: f[safe: h.col("currency")].currencyCode,
                                              fee: absOr0(PfNumber.parse(f[safe: h.col("comm/fee")], decimal: "."))))
            case "Dividends", "Withholding Tax":
                let desc = f[safe: h.col("description")]
                guard let day = PfDates.day(f[safe: h.col("date")]), let amount = PfNumber.parse(f[safe: h.col("amount")], decimal: "."),
                      let g = PfRegex.groups("^([A-Za-z0-9.\\- ]+?)\\(([A-Z]{2}[A-Z0-9]{9}[0-9])\\)", desc) else {
                    draft.skipped.append((n + 1, "unreadable")); continue
                }
                let symbol = g[0].trimmingCharacters(in: .whitespaces)
                if section == "Withholding Tax" { taxes.append(("\(symbol)|\(day)", amount)); continue }
                var qty = 1.0, price = amount
                if let per = PfRegex.groups("([0-9]+(?:\\.[0-9]+)?) per Share", desc), let ps = Double(per[0]), ps > 0 {
                    qty = (amount / ps * 10000).rounded() / 10000; price = ps
                }
                draft.rows.append(PfImportRow(line: n + 1, type: .dividend, day: day, symbol: symbol, isin: g[1],
                                              quantity: qty, price: price, currency: f[safe: h.col("currency")].currencyCode))
            default: continue
            }
        }
        attachTax(&draft.rows, taxes: taxes) { "\($0.symbol)|\($0.day)" }
        return draft
    }

    /// Flex Query (таблица сделок с названиями колонок TradeDate, TradePrice, IBCommission…).
    private static func parseFlex(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id)
        guard let hi = t.headerIndex(needs: ["symbol", "tradeprice"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        for (n, f) in t.rows.enumerated() where n > hi {
            let cls = f[safe: h.col("assetclass")]
            if !cls.isEmpty && cls != "STK" && cls != "Stocks" { draft.skipped.append((n + 1, "asset: \(cls)")); continue }
            guard let q = PfNumber.parse(f[safe: h.col("quantity")], decimal: "."), q != 0,
                  let p = PfNumber.parse(f[safe: h.col("tradeprice")], decimal: "."),
                  let day = PfDates.day(f[safe: h.col("tradedate", "datetime", "date/time")]) else { draft.skipped.append((n + 1, "unreadable")); continue }
            let side = f[safe: h.col("buy/sell")].uppercased()
            let sell = side.hasPrefix("S") || (side.isEmpty && q < 0)
            draft.rows.append(PfImportRow(line: n + 1, type: sell ? .sell : .buy, day: day,
                                          symbol: f[safe: h.col("symbol")], isin: f[safe: h.col("isin")], name: f[safe: h.col("description")],
                                          quantity: abs(q), price: p, currency: f[safe: h.col("currencyprimary", "currency")].currencyCode,
                                          fee: absOr0(PfNumber.parse(f[safe: h.col("ibcommission", "commission")], decimal: ".")),
                                          ref: f[safe: h.col("tradeid", "transactionid", "ibexecid")].prefixed("ibkr:")))
        }
        return draft
    }
}

// MARK: Trade Republic

enum PfTradeRepublicParser: PfBrokerParser {
    static let id = "traderepublic"
    static let title = "Trade Republic"

    static func score(_ t: PfTable) -> Int {
        t.headerIndex(needs: ["asset_class", "transaction_id", "symbol"]) != nil ? 100 : 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id)
        guard let hi = t.headerIndex(needs: ["asset_class", "transaction_id"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        for (n, f) in t.rows.enumerated() where n > hi {
            let type = f[safe: h.col("type")].uppercased()
            let kind: PfTxType
            switch type {
            case "BUY": kind = .buy
            case "SELL": kind = .sell
            case "DIVIDEND": kind = .dividend
            default: draft.skipped.append((n + 1, "type: \(type)")); continue
            }
            let cls = f[safe: h.col("asset_class")].uppercased()
            guard cls.isEmpty || ["STOCK", "FUND", "ETF", "CRYPTO"].contains(cls) else { draft.skipped.append((n + 1, "asset: \(cls)")); continue }
            guard let day = PfDates.day(f[safe: h.col("date")].isEmpty ? f[safe: h.col("datetime")] : f[safe: h.col("date")]) else {
                draft.skipped.append((n + 1, "date")); continue
            }
            let shares = abs(PfNumber.parse(f[safe: h.col("shares")], decimal: ".") ?? 0)
            let amount = abs(PfNumber.parse(f[safe: h.col("amount")], decimal: ".") ?? 0)
            let tax = absOr0(PfNumber.parse(f[safe: h.col("tax")], decimal: "."))
            var qty = shares, price = PfNumber.parse(f[safe: h.col("price")], decimal: ".") ?? 0
            if kind == .dividend {
                // В выгрузке сумма дивиденда — после налога: брутто = сумма + налог.
                let gross = amount + tax
                if qty > 0 { price = gross / qty } else { qty = 1; price = gross }
            } else if price == 0, qty > 0 { price = amount / qty }
            draft.rows.append(PfImportRow(line: n + 1, type: kind, day: day, symbol: "", isin: f[safe: h.col("symbol")],
                                          name: f[safe: h.col("name")], quantity: qty, price: price,
                                          currency: f[safe: h.col("currency")].currencyCode,
                                          fee: absOr0(PfNumber.parse(f[safe: h.col("fee")], decimal: ".")), tax: tax,
                                          ref: f[safe: h.col("transaction_id")].prefixed("tr:")))
        }
        return draft
    }
}

// MARK: DEGIRO (Transactions и Account)

enum PfDegiroParser: PfBrokerParser {
    static let id = "degiro"
    static let title = "DEGIRO"

    private static let isinNeeds = ["isin"]
    private static func transactionsHeader(_ t: PfTable) -> Int? {
        for (i, r) in t.rows.prefix(10).enumerated() {
            let h = PfHeader(r)
            if h.col("isin") != nil, h.col("producto", "product", "produkt", "prodotto") != nil,
               h.col("precio", "price", "koers", "prezzo", "kurs") != nil, h.col("order id", "id orden", "order-id", "id ordine") != nil
                || h.col("numero", "número", "number", "aantal", "quantity", "anzahl") != nil { return i }
        }
        return nil
    }
    private static func accountHeader(_ t: PfTable) -> Int? {
        for (i, r) in t.rows.prefix(10).enumerated() {
            let h = PfHeader(r)
            if h.col("isin") != nil, h.col("descripcion", "description", "omschrijving", "beschreibung") != nil,
               h.col("variacion", "change", "mutatie", "veranderung") != nil { return i }
        }
        return nil
    }

    static func score(_ t: PfTable) -> Int {
        if accountHeader(t) != nil, transactionsHeader(t) == nil { return 85 }
        return transactionsHeader(t) != nil ? 95 : 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        if let hi = accountHeader(t) { return parseAccount(t, hi) }
        guard let hi = transactionsHeader(t) else { return PfImportDraft(brokerId: id) }
        var draft = PfImportDraft(brokerId: id)
        let h = PfHeader(t.rows[hi])
        let dates = t.rows.dropFirst(hi + 1).map { $0[safe: h.col("fecha", "date", "datum", "data")] }
        let order = PfDates.inferOrder(Array(dates)).orFallback(.dayFirst)
        let priceCol = h.col("precio", "price", "koers", "prezzo", "kurs")
        let qtyCol = h.col("numero", "número", "number", "aantal", "quantity", "anzahl", "quantità", "quantita")
        let feeCol = h.col("costes de transaccion", "costes", "transaction and/or third party fees", "fees", "kosten", "transactiekosten", "gebuhren", "commissioni")
        let fxCol = h.col("tipo de cambio", "exchange rate", "wisselkoers", "wechselkurs", "tasso di cambio")
        for (n, f) in t.rows.enumerated() where n > hi {
            guard let q = PfNumber.parse(f[safe: qtyCol]), q != 0, let price = PfNumber.parse(f[safe: priceCol]),
                  let day = PfDates.day(f[safe: h.col("fecha", "date", "datum", "data")], order: order) else {
                draft.skipped.append((n + 1, "unreadable")); continue
            }
            // Валюта — безымянная колонка сразу после цены.
            let currency = priceCol.map { f[safe: $0 + 1] }.flatMap { $0.count == 3 ? $0.uppercased() : nil }
            var fee = absOr0(PfNumber.parse(f[safe: feeCol]))
            let rate = PfNumber.parse(f[safe: fxCol]) ?? 1
            if let currency, currency != "EUR", rate > 0 { fee *= rate }   // комиссии DEGIRO — в евро; переводим в валюту сделки
            draft.rows.append(PfImportRow(line: n + 1, type: q > 0 ? .buy : .sell, day: day, isin: f[safe: h.col("isin")],
                                          name: f[safe: h.col("producto", "product", "produkt", "prodotto")],
                                          quantity: abs(q), price: price, currency: currency, fee: fee,
                                          ref: f[safe: h.col("id orden", "order id", "order-id", "id ordine")].prefixed("dg:")))
        }
        return draft
    }

    /// Выписка по счёту: дивиденды и налог на дивиденды.
    private static func parseAccount(_ t: PfTable, _ hi: Int) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id)
        let h = PfHeader(t.rows[hi])
        let dateCol = h.col("fecha", "date", "datum", "data")
        let dates = t.rows.dropFirst(hi + 1).map { $0[safe: dateCol] }
        let order = PfDates.inferOrder(Array(dates)).orFallback(.dayFirst)
        let changeCol = h.col("variacion", "change", "mutatie", "veranderung")
        var taxes: [(key: String, amount: Double)] = []
        for (n, f) in t.rows.enumerated() where n > hi {
            let desc = PfTable.normalize(f[safe: h.col("descripcion", "description", "omschrijving", "beschreibung")])
            guard desc.contains("dividend") || desc.contains("dividendo") else { continue }
            // В выгрузке под заголовком «Variación» стоит валюта, а сумма — в безымянной колонке справа.
            guard let day = PfDates.day(f[safe: dateCol], order: order), let amount = PfNumber.parse(f[safe: changeCol.map { $0 + 1 }]) else {
                draft.skipped.append((n + 1, "unreadable")); continue
            }
            let isin = f[safe: h.col("isin")]
            let isTax = desc.contains("belasting") || desc.contains("tax") || desc.contains("retencion") || desc.contains("impuesto") || desc.contains("steuer")
            if isTax { taxes.append(("\(isin)|\(day)", amount)); continue }
            let currency = changeCol.map { f[safe: $0] }.flatMap { $0.count == 3 ? $0.uppercased() : nil }
            draft.rows.append(PfImportRow(line: n + 1, type: .dividend, day: day, isin: isin,
                                          name: f[safe: h.col("producto", "product", "produkt")], quantity: 1, price: abs(amount),
                                          currency: currency))
        }
        attachTax(&draft.rows, taxes: taxes) { "\($0.isin)|\($0.day)" }
        return draft
    }
}

// MARK: eToro

enum PfEToroParser: PfBrokerParser {
    static let id = "etoro"
    static let title = "eToro"

    static func score(_ t: PfTable) -> Int {
        if t.headerIndex(needs: ["position id", "action", "open date", "close date"]) != nil { return 100 }
        if t.headerIndex(needs: ["net dividend received"]) != nil { return 100 }
        return 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id, defaultCurrency: "USD")
        if let hi = t.headerIndex(needs: ["net dividend received"]) {
            let h = PfHeader(t.rows[hi])
            for (n, f) in t.rows.enumerated() where n > hi {
                guard let net = PfNumber.parse(f[safe: h.col("net dividend received")], decimal: "."),
                      let day = PfDates.day(f[safe: h.col("date of payment")], order: .dayFirst) else { draft.skipped.append((n + 1, "unreadable")); continue }
                let tax = absOr0(PfNumber.parse(f[safe: h.col("withholding tax amount")], decimal: "."))
                draft.rows.append(PfImportRow(line: n + 1, type: .dividend, day: day, isin: f[safe: h.col("isin")],
                                              name: f[safe: h.col("instrument name")], quantity: 1, price: abs(net) + tax, tax: tax,
                                              ref: f[safe: h.col("position id")].prefixed("etoro:div:").appending(day)))
            }
            return draft
        }
        guard let hi = t.headerIndex(needs: ["position id", "action", "open date"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        for (n, f) in t.rows.enumerated() where n > hi {
            let action = f[safe: h.col("action")]
            let isBuy = action.lowercased().hasPrefix("buy"), isSell = action.lowercased().hasPrefix("sell")
            guard isBuy || isSell else { draft.skipped.append((n + 1, "action")); continue }
            let leverage = PfNumber.parse(f[safe: h.col("leverage")], decimal: ".") ?? 1
            if leverage > 1 || isSell { draft.skipped.append((n + 1, "CFD / short")); continue }   // с плечом и короткие — не акции
            let isinText = f[safe: h.col("isin")]
            guard let units = PfNumber.parse(f[safe: h.col("units")], decimal: "."), units > 0,
                  let openRate = PfNumber.parse(f[safe: h.col("open rate")], decimal: "."),
                  let openDay = PfDates.day(f[safe: h.col("open date")], order: .dayFirst) else { draft.skipped.append((n + 1, "unreadable")); continue }
            let closeRate = PfNumber.parse(f[safe: h.col("close rate")], decimal: ".")
            let closeDay = PfDates.day(f[safe: h.col("close date")], order: .dayFirst)
            let instrument = String(action.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            let looksLikeTicker = !instrument.contains(" ") && instrument.count <= 8
            let posId = f[safe: h.col("position id")]
            func row(_ type: PfTxType, _ day: String, _ price: Double, _ suffix: String) -> PfImportRow {
                PfImportRow(line: n + 1, type: type, day: day, symbol: looksLikeTicker ? instrument : "", isin: isinText,
                            name: looksLikeTicker ? "" : instrument, quantity: units, price: price, ref: "etoro:\(posId):\(suffix)")
            }
            draft.rows.append(row(.buy, openDay, openRate, "o"))
            // Закрытая позиция: добавляем и продажу (у ещё открытой даты закрытия нет).
            if let closeDay, let closeRate, closeRate > 0 { draft.rows.append(row(.sell, closeDay, closeRate, "c")) }
        }
        return draft
    }
}

// MARK: Revolut

enum PfRevolutParser: PfBrokerParser {
    static let id = "revolut"
    static let title = "Revolut"

    static func score(_ t: PfTable) -> Int {
        t.headerIndex(needs: ["ticker", "type", "price per share", "total amount"]) != nil ? 100 : 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id)
        guard let hi = t.headerIndex(needs: ["ticker", "price per share"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        for (n, f) in t.rows.enumerated() where n > hi {
            let type = f[safe: h.col("type")].uppercased()
            let kind: PfTxType
            if type.hasPrefix("BUY") { kind = .buy } else if type.hasPrefix("SELL") { kind = .sell }
            else if type == "DIVIDEND" { kind = .dividend } else { draft.skipped.append((n + 1, "type: \(type)")); continue }
            guard let day = PfDates.day(f[safe: h.col("date")]) else { draft.skipped.append((n + 1, "date")); continue }
            let priceText = f[safe: h.col("price per share")], totalText = f[safe: h.col("total amount")]
            let currency = f[safe: h.col("currency")].currencyCode ?? PfNumber.currency(in: priceText) ?? PfNumber.currency(in: totalText)
            var qty = abs(PfNumber.parse(f[safe: h.col("quantity")], decimal: ".") ?? 0)
            var price = PfNumber.parse(priceText, decimal: ".") ?? 0
            let total = abs(PfNumber.parse(totalText, decimal: ".") ?? 0)
            if kind == .dividend { if qty == 0 || price == 0 { qty = 1; price = total } }
            else if price == 0, qty > 0 { price = total / qty }
            draft.rows.append(PfImportRow(line: n + 1, type: kind, day: day, symbol: f[safe: h.col("ticker")],
                                          quantity: qty, price: abs(price), currency: currency))
        }
        return draft
    }
}

// MARK: XTB (Cash operations)

enum PfXTBParser: PfBrokerParser {
    static let id = "xtb"
    static let title = "XTB"

    static func score(_ t: PfTable) -> Int {
        t.headerIndex(needs: ["type", "time", "symbol", "comment", "amount"]) != nil ? 100 : 0
    }

    /// Суффикс XTB → суффикс Yahoo/нашего каталога.
    static func ourSymbol(_ xtb: String) -> String {
        let parts = xtb.uppercased().split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return xtb.uppercased() }
        let map = ["US": "", "DE": ".DE", "UK": ".L", "ES": ".MC", "FR": ".PA", "IT": ".MI", "NL": ".AS", "PL": ".WA", "CH": ".SW",
                   "PT": ".LS", "BE": ".BR", "DK": ".CO", "SE": ".ST", "FI": ".HE", "NO": ".OL", "CZ": ".PR", "HU": ".BD"]
        return parts[0] + (map[parts[1]] ?? "")
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id)
        guard let hi = t.headerIndex(needs: ["type", "time", "symbol", "comment"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        var taxes: [(key: String, amount: Double)] = []
        let dates = t.rows.dropFirst(hi + 1).map { $0[safe: h.col("time")] }
        let order = PfDates.inferOrder(Array(dates)).orFallback(.dayFirst)
        for (n, f) in t.rows.enumerated() where n > hi {
            let type = PfTable.normalize(f[safe: h.col("type")])
            let comment = f[safe: h.col("comment")]
            let symbolRaw = f[safe: h.col("symbol")]
            guard let day = PfDates.day(f[safe: h.col("time")], order: order) else { continue }
            let symbol = ourSymbol(symbolRaw)
            let idText = f[safe: h.col("id")]
            if type == "stock purchase" || type == "stock sale" || type == "zakup akcji" || type == "sprzedaz akcji" {
                guard let g = PfRegex.groups("(OPEN|CLOSE) (BUY|SELL) ([0-9.]+)(?:/[0-9.]+)? @ ([0-9.]+)", comment),
                      let q = Double(g[2]), let p = Double(g[3]) else { draft.skipped.append((n + 1, "comment")); continue }
                let sell = type == "stock sale" || type == "sprzedaz akcji"
                draft.rows.append(PfImportRow(line: n + 1, type: sell ? .sell : .buy, day: day, symbol: symbol, quantity: q, price: p,
                                              ref: idText.prefixed("xtb:")))
            } else if type == "dividend" || type == "dywidenda" {
                let amount = abs(PfNumber.parse(f[safe: h.col("amount")], decimal: ".") ?? 0)
                var qty = 1.0, price = amount
                if let g = PfRegex.groups("([A-Z]{3}) ([0-9.]+)/ ?SHR", comment), let ps = Double(g[1]), ps > 0 {
                    qty = (amount / ps * 10000).rounded() / 10000; price = ps
                }
                draft.rows.append(PfImportRow(line: n + 1, type: .dividend, day: day, symbol: symbol, quantity: qty, price: price,
                                              ref: idText.prefixed("xtb:")))
            } else if type.contains("withholding") || type.contains("podatek") {
                taxes.append(("\(symbol)|\(day)", PfNumber.parse(f[safe: h.col("amount")], decimal: ".") ?? 0))
            }
        }
        attachTax(&draft.rows, taxes: taxes) { "\($0.symbol)|\($0.day)" }
        return draft
    }
}

// MARK: Charles Schwab

enum PfSchwabParser: PfBrokerParser {
    static let id = "schwab"
    static let title = "Charles Schwab"

    static func score(_ t: PfTable) -> Int {
        t.headerIndex(needs: ["date", "action", "symbol", "description", "fees & comm"]) != nil ? 100 : 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id, defaultCurrency: "USD")
        guard let hi = t.headerIndex(needs: ["date", "action", "symbol", "fees & comm"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        var taxes: [(key: String, amount: Double)] = []
        for (n, f) in t.rows.enumerated() where n > hi {
            let action = PfTable.normalize(f[safe: h.col("action")])
            let symbol = f[safe: h.col("symbol")]
            guard let day = PfDates.day(f[safe: h.col("date")], order: .monthFirst), !symbol.isEmpty else { continue }
            if symbol.contains(" ") { draft.skipped.append((n + 1, "option")); continue }
            let amount = PfNumber.parse(f[safe: h.col("amount")], decimal: ".")
            if action == "buy" || action == "sell" || action == "reinvest shares" {
                guard let q = PfNumber.parse(f[safe: h.col("quantity")], decimal: "."), q > 0,
                      let p = PfNumber.parse(f[safe: h.col("price")], decimal: ".") else { draft.skipped.append((n + 1, "unreadable")); continue }
                draft.rows.append(PfImportRow(line: n + 1, type: action == "sell" ? .sell : .buy, day: day, symbol: symbol,
                                              name: f[safe: h.col("description")], quantity: q, price: p,
                                              fee: absOr0(PfNumber.parse(f[safe: h.col("fees & comm")], decimal: "."))))
            } else if action.contains("div") {
                guard let a = amount else { continue }
                draft.rows.append(PfImportRow(line: n + 1, type: .dividend, day: day, symbol: symbol,
                                              name: f[safe: h.col("description")], quantity: 1, price: abs(a)))
            } else if action.contains("nra tax") || action.contains("foreign tax") {
                taxes.append(("\(symbol)|\(day)", amount ?? 0))
            }
        }
        attachTax(&draft.rows, taxes: taxes) { "\($0.symbol)|\($0.day)" }
        return draft
    }
}

// MARK: Fidelity

enum PfFidelityParser: PfBrokerParser {
    static let id = "fidelity"
    static let title = "Fidelity"

    static func score(_ t: PfTable) -> Int {
        t.headerIndex(needs: ["run date", "action", "symbol", "security description"]) != nil ? 100 : 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id, defaultCurrency: "USD")
        guard let hi = t.headerIndex(needs: ["run date", "action", "symbol"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        var taxes: [(key: String, amount: Double)] = []
        for (n, f) in t.rows.enumerated() where n > hi {
            let action = f[safe: h.col("action")].uppercased()
            let symbol = f[safe: h.col("symbol")]
            guard let day = PfDates.day(f[safe: h.col("run date")], order: .monthFirst), !symbol.isEmpty else { continue }
            if symbol.hasPrefix("-") { draft.skipped.append((n + 1, "option")); continue }
            let amount = PfNumber.parse(f[safe: h.col("amount")], decimal: ".")
            let fee = absOr0(PfNumber.parse(f[safe: h.col("commission")], decimal: ".")) + absOr0(PfNumber.parse(f[safe: h.col("fees")], decimal: "."))
            if action.hasPrefix("YOU BOUGHT") || action.hasPrefix("YOU SOLD") || action.hasPrefix("REINVESTMENT") {
                guard let q = PfNumber.parse(f[safe: h.col("quantity")], decimal: "."), q != 0,
                      let p = PfNumber.parse(f[safe: h.col("price")], decimal: ".") else { draft.skipped.append((n + 1, "unreadable")); continue }
                draft.rows.append(PfImportRow(line: n + 1, type: action.hasPrefix("YOU SOLD") ? .sell : .buy, day: day, symbol: symbol,
                                              name: f[safe: h.col("security description")], quantity: abs(q), price: p, fee: fee))
            } else if action.hasPrefix("DIVIDEND RECEIVED") {
                guard let a = amount else { continue }
                draft.rows.append(PfImportRow(line: n + 1, type: .dividend, day: day, symbol: symbol,
                                              name: f[safe: h.col("security description")], quantity: 1, price: abs(a)))
            } else if action.contains("NON-RESIDENT TAX") || action.contains("FOREIGN TAX") {
                taxes.append(("\(symbol)|\(day)", amount ?? 0))
            }
        }
        attachTax(&draft.rows, taxes: taxes) { "\($0.symbol)|\($0.day)" }
        return draft
    }
}

// MARK: Robinhood

enum PfRobinhoodParser: PfBrokerParser {
    static let id = "robinhood"
    static let title = "Robinhood"

    static func score(_ t: PfTable) -> Int {
        t.headerIndex(needs: ["activity date", "instrument", "trans code"]) != nil ? 100 : 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id, defaultCurrency: "USD")
        guard let hi = t.headerIndex(needs: ["activity date", "instrument", "trans code"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        var taxes: [(key: String, amount: Double)] = []
        for (n, f) in t.rows.enumerated() where n > hi {
            let code = f[safe: h.col("trans code")].uppercased()
            let symbol = f[safe: h.col("instrument")]
            guard let day = PfDates.day(f[safe: h.col("activity date")], order: .monthFirst), !symbol.isEmpty else { continue }
            let amount = PfNumber.parse(f[safe: h.col("amount")], decimal: ".")
            switch code {
            case "BUY", "SELL":
                guard let q = PfNumber.parse(f[safe: h.col("quantity")], decimal: "."), q > 0,
                      let p = PfNumber.parse(f[safe: h.col("price")], decimal: ".") else { draft.skipped.append((n + 1, "unreadable")); continue }
                draft.rows.append(PfImportRow(line: n + 1, type: code == "SELL" ? .sell : .buy, day: day, symbol: symbol,
                                              name: f[safe: h.col("description")], quantity: q, price: p))
            case "CDIV":
                guard let a = amount else { continue }
                draft.rows.append(PfImportRow(line: n + 1, type: .dividend, day: day, symbol: symbol, quantity: 1, price: abs(a)))
            case "DTAX":
                taxes.append(("\(symbol)|\(day)", amount ?? 0))
            default: continue
            }
        }
        attachTax(&draft.rows, taxes: taxes) { "\($0.symbol)|\($0.day)" }
        return draft
    }
}

// MARK: Yahoo Finance (экспорт портфеля)

enum PfYahooParser: PfBrokerParser {
    static let id = "yahoo"
    static let title = "Yahoo Finance"

    static func score(_ t: PfTable) -> Int {
        t.headerIndex(needs: ["symbol", "trade date", "purchase price", "quantity"]) != nil ? 100 : 0
    }

    static func parse(_ t: PfTable) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id)
        guard let hi = t.headerIndex(needs: ["symbol", "trade date", "purchase price"]) else { return draft }
        let h = PfHeader(t.rows[hi])
        for (n, f) in t.rows.enumerated() where n > hi {
            let symbol = f[safe: h.col("symbol")]
            guard !symbol.isEmpty else { continue }
            guard let q = PfNumber.parse(f[safe: h.col("quantity")], decimal: "."), q != 0,
                  let p = PfNumber.parse(f[safe: h.col("purchase price")], decimal: "."),
                  let day = PfDates.day(f[safe: h.col("trade date")]) else {
                draft.skipped.append((n + 1, "no trade")); continue     // строка списка наблюдения
            }
            draft.rows.append(PfImportRow(line: n + 1, type: q > 0 ? .buy : .sell, day: day, symbol: symbol, quantity: abs(q), price: p,
                                          fee: absOr0(PfNumber.parse(f[safe: h.col("commission")], decimal: "."))))
        }
        return draft
    }
}

// MARK: Любой формат: колонки вручную

struct PfColumnMapping: Equatable {
    var hasHeader = true
    var date: Int?
    var type: Int?
    var symbol: Int?
    var isin: Int?
    var name: Int?
    var quantity: Int?
    var price: Int?
    var amount: Int?
    var currency: Int?
    var fee: Int?
    var tax: Int?
    var ref: Int?
    var dateOrder: PfDateOrder = .auto
    var decimal: Character?
    var defaultCurrency: String?

    var isUsable: Bool { date != nil && (symbol != nil || isin != nil || name != nil) && quantity != nil && (price != nil || amount != nil) }

    /// Подбирает колонки по названиям (английские, испанские, немецкие, французские, итальянские).
    static func guess(headerRow: [String]) -> PfColumnMapping {
        let h = PfHeader(headerRow)
        var m = PfColumnMapping()
        m.date = h.col("date", "fecha", "datum", "data", "trade date", "time", "datetime")
        m.type = h.col("type", "tipo", "typ", "action", "side", "operation", "operacion", "buy/sell", "transaction")
        m.symbol = h.col("symbol", "ticker", "simbolo", "instrument", "code", "valor", "wertpapier", "titre", "titolo")
        m.isin = h.col("isin")
        m.name = h.col("name", "product", "producto", "produkt", "security", "description", "descripcion", "nombre")
        m.quantity = h.col("quantity", "qty", "shares", "units", "cantidad", "numero", "anzahl", "stuck", "quantite", "quantita", "amount of shares")
        m.price = h.col("price", "precio", "kurs", "prix", "prezzo")
        m.amount = h.col("total", "amount", "importe", "betrag", "montant", "importo", "value")
        m.currency = h.col("currency", "moneda", "divisa", "wahrung", "devise", "valuta")
        m.fee = h.col("fee", "commission", "comision", "gebuhr", "frais", "costes", "costs")
        m.tax = h.col("withholding", "tax", "impuesto", "steuer", "retencion")
        m.ref = h.col("order id", "transaction id", "trade id", "reference")
        if m.name == m.symbol { m.name = nil }
        if m.amount == m.quantity || m.amount == m.price { m.amount = nil }
        return m
    }
}

enum PfGenericParser {
    static let id = "generic"
    static let title = "Other format (map columns)"

    static func txType(of text: String) -> PfTxType? {
        let s = PfTable.normalize(text)
        if s.isEmpty { return nil }
        let buy = ["buy", "bought", "purchase", "compra", "comprar", "kauf", "achat", "acquisto", "acquista", "long", "cumpara"]
        let sell = ["sell", "sold", "sale", "venta", "vender", "verkauf", "vente", "vendita", "short"]
        if s.contains("dividen") || s.contains("div.") || s == "div" || s.contains("dividende") { return .dividend }
        if buy.contains(where: { s.contains($0) }) { return .buy }
        if sell.contains(where: { s.contains($0) }) { return .sell }
        return nil
    }

    static func parse(_ t: PfTable, mapping m: PfColumnMapping) -> PfImportDraft {
        var draft = PfImportDraft(brokerId: id, defaultCurrency: m.defaultCurrency)
        let start = m.hasHeader ? 1 : 0
        let dates = t.rows.dropFirst(start).map { $0[safe: m.date] }
        let order = m.dateOrder == .auto ? PfDates.inferOrder(Array(dates)) : m.dateOrder
        for (n, f) in t.rows.enumerated() where n >= start {
            guard let day = PfDates.day(f[safe: m.date], order: order) else { draft.skipped.append((n + 1, "date")); continue }
            let q = PfNumber.parse(f[safe: m.quantity], decimal: m.decimal)
            guard let q, q != 0 else { draft.skipped.append((n + 1, "quantity")); continue }
            var kind = m.type.flatMap { txType(of: f[safe: $0]) }
            if kind == nil {
                if m.type != nil, !f[safe: m.type].isEmpty { draft.skipped.append((n + 1, "type")); continue }
                kind = q < 0 ? .sell : .buy
            }
            var price = PfNumber.parse(f[safe: m.price], decimal: m.decimal)
            if price == nil || price == 0, let total = PfNumber.parse(f[safe: m.amount], decimal: m.decimal) { price = abs(total) / abs(q) }
            guard let price else { draft.skipped.append((n + 1, "price")); continue }
            let currencyText = f[safe: m.currency]
            let currency = currencyText.count == 3 ? currencyText.uppercased() : PfNumber.currency(in: f[safe: m.price])
            draft.rows.append(PfImportRow(line: n + 1, type: kind!, day: day, symbol: f[safe: m.symbol].uppercased(),
                                          isin: f[safe: m.isin].uppercased(), name: f[safe: m.name], quantity: abs(q), price: abs(price),
                                          currency: currency, fee: absOr0(PfNumber.parse(f[safe: m.fee], decimal: m.decimal)),
                                          tax: absOr0(PfNumber.parse(f[safe: m.tax], decimal: m.decimal)),
                                          ref: f[safe: m.ref].prefixed("csv:")))
        }
        return draft
    }
}

// MARK: Реестр

enum PfImporters {
    static let parsers: [any PfBrokerParser.Type] = [
        PfIBKRParser.self, PfTradeRepublicParser.self, PfDegiroParser.self, PfEToroParser.self, PfRevolutParser.self,
        PfXTBParser.self, PfSchwabParser.self, PfFidelityParser.self, PfRobinhoodParser.self, PfYahooParser.self
    ]

    struct Choice: Identifiable { let id: String; let title: String }
    static var choices: [Choice] { parsers.map { Choice(id: $0.id, title: $0.title) } }

    static func parser(id: String) -> (any PfBrokerParser.Type)? { parsers.first { $0.id == id } }

    /// Формат с лучшим совпадением; nil — ни один не подошёл (нужно сопоставление вручную).
    static func detect(_ table: PfTable) -> (any PfBrokerParser.Type)? {
        let scored = parsers.map { ($0, $0.score(table)) }.filter { $0.1 > 0 }
        return scored.max { $0.1 < $1.1 }?.0
    }
}

// MARK: мелочи

private extension String {
    /// Трёхбуквенный код валюты в верхнем регистре или nil.
    var currencyCode: String? { count == 3 ? uppercased() : nil }
    func prefixed(_ p: String) -> String { isEmpty ? "" : p + self }
    func appending(_ day: String) -> String { isEmpty ? "" : self + "|" + day }
}

private extension PfDateOrder {
    func orFallback(_ other: PfDateOrder) -> PfDateOrder { self == .auto ? other : self }
}
