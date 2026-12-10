import Foundation

// Публичный API расчёта партий (лотов) — основа будущего налогового модуля.
// Чистые функции без сети и интерфейса. Налоговых правил здесь нет: только факты —
// какие партии куплены, какие закрыты какой продажей, какие дивиденды и сколько удержано.

/// Способ учёта себестоимости при продаже.
enum PfLotMethod: String, Codable, CaseIterable, Identifiable {
    /// Первым продаётся то, что куплено первым (по каждой бумаге отдельно).
    case fifo
    /// Средняя цена: все покупки бумаги — одна «корзина» со средней себестоимостью.
    case average
    /// Первым продаётся то, что куплено последним (Италия).
    case lifo
    var id: String { rawValue }

    /// Способ, по которому приложение показывает позиции и результат.
    static let display: PfLotMethod = .average
}

/// Открытая (ещё не проданная) партия. При способе `average` партия одна на бумагу.
struct PfOpenLot: Identifiable, Equatable {
    var id: UUID                // id сделки покупки (при average — первой покупки)
    var ticker: String
    var openDay: String         // день покупки (первой покупки при average)
    var quantity: Double        // остаток штук
    var currency: String        // валюта сделки
    var costTxn: Double         // себестоимость остатка в валюте сделки (с комиссией)
    var costBase: Double        // то же в базовой валюте по курсу дня покупки
    var costQuote: Double       // то же в валюте котировки (для средней цены на экране)
    var unitCostTxn: Double { quantity > 0 ? costTxn / quantity : 0 }
}

/// Реализованный результат: часть продажи, закрывшая часть партии.
struct PfRealizedGain: Identifiable, Equatable {
    var id = UUID()
    var ticker: String
    var sellId: UUID
    var sellDay: String
    var buyDay: String?         // nil при способе average
    var quantity: Double
    var currency: String        // валюта сделки
    var proceeds: Double        // выручка за вычетом комиссии, в валюте сделки
    var cost: Double            // себестоимость в валюте сделки
    var proceedsBase: Double    // в базовой валюте по курсу дня продажи
    var costBase: Double        // в базовой валюте по курсу дня(й) покупки
    var gain: Double { proceeds - cost }
    var gainBase: Double { proceedsBase - costBase }
    /// Сколько дней партия была на руках (nil при average).
    var holdingDays: Int? {
        guard let b = buyDay, let d0 = PfDay.date(b), let d1 = PfDay.date(sellDay) else { return nil }
        return Int((d1.timeIntervalSince(d0) / 86400).rounded())
    }
}

/// Дивиденд с удержанием.
struct PfDividendRecord: Identifiable, Equatable {
    var id: UUID                // id сделки-дивиденда
    var ticker: String
    var day: String
    var currency: String
    var gross: Double           // до налога и комиссии
    var withholding: Double     // удержано у источника
    var fee: Double
    var net: Double { gross - withholding - fee }
    var grossBase: Double
    var withholdingBase: Double
    var netBase: Double
}

/// Продажа больше, чем было на руках (лишнее не учитывается).
struct PfOversell: Equatable {
    var ticker: String
    var day: String
    var missingQuantity: Double
}

struct PfLedger {
    var method: PfLotMethod
    var openLots: [PfOpenLot] = []
    var gains: [PfRealizedGain] = []
    var dividends: [PfDividendRecord] = []
    var oversells: [PfOversell] = []
    /// Сумма всех покупок (с комиссией) в базовой валюте.
    var invested = 0.0
    /// Для какой-то суммы не нашёлся курс — она учтена без пересчёта.
    var missingFX = false

    func lots(of ticker: String) -> [PfOpenLot] { openLots.filter { $0.ticker == ticker } }
    func quantity(of ticker: String) -> Double { lots(of: ticker).reduce(0) { $0 + $1.quantity } }
    func realizedBase(of ticker: String? = nil) -> Double {
        gains.filter { ticker == nil || $0.ticker == ticker }.reduce(0) { $0 + $1.gainBase }
    }
    func dividendsNetBase(of ticker: String? = nil) -> Double {
        dividends.filter { ticker == nil || $0.ticker == ticker }.reduce(0) { $0 + $1.netBase }
    }
    func withholdingBase(of ticker: String? = nil) -> Double {
        dividends.filter { ticker == nil || $0.ticker == ticker }.reduce(0) { $0 + $1.withholdingBase }
    }

    /// Строит книгу партий из сделок. `quoteCurrency` — валюта котировки бумаги (для средней цены в её валюте);
    /// если не задана, берётся валюта сделки.
    static func build(transactions: [MyPortfolio.Transaction], method: PfLotMethod, base: PfBase, fx: PfFX,
                      quoteCurrency: (String) -> String? = { _ in nil }) -> PfLedger {
        var ledger = PfLedger(method: method)
        let baseCode = base.rawValue

        struct Lot { var id: UUID; var day: String; var qty: Double; var currency: String
            var costTxn: Double; var costBase: Double; var costQuote: Double }
        var lots: [String: [Lot]] = [:]

        func toBase(_ amount: Double, _ cur: String, _ day: String) -> Double {
            if let v = fx.convert(amount, from: cur, to: baseCode, on: day) { return v }
            ledger.missingFX = true
            return amount
        }

        for t in PfCalc.ordered(transactions) {
            let qc = quoteCurrency(t.ticker) ?? t.currency
            switch t.type {
            case .buy:
                let cost = t.gross + t.fee
                let costBase = toBase(cost, t.currency, t.day)
                let costQuote = fx.convert(cost, from: t.currency, to: qc, on: t.day) ?? cost
                ledger.invested += costBase
                if method == .average, var pool = lots[t.ticker]?.first {
                    pool.qty += t.quantity; pool.costTxn += cost; pool.costBase += costBase; pool.costQuote += costQuote
                    lots[t.ticker] = [pool]
                } else {
                    lots[t.ticker, default: []].append(Lot(id: t.id, day: t.day, qty: t.quantity, currency: t.currency,
                                                            costTxn: cost, costBase: costBase, costQuote: costQuote))
                }
            case .sell:
                guard t.quantity > 0 else { continue }
                var list = lots[t.ticker] ?? []
                var remaining = t.quantity
                var pieces: [(lot: Lot, take: Double, txn: Double, base: Double)] = []
                while remaining > 1e-12, !list.isEmpty {
                    let i = method == .lifo ? list.count - 1 : 0
                    let take = min(remaining, list[i].qty)
                    let share = take / list[i].qty
                    let ctxn = list[i].costTxn * share, cbase = list[i].costBase * share, cq = list[i].costQuote * share
                    pieces.append((list[i], take, ctxn, cbase))
                    list[i].costTxn -= ctxn; list[i].costBase -= cbase; list[i].costQuote -= cq
                    list[i].qty -= take
                    remaining -= take
                    if list[i].qty <= 1e-12 { list.remove(at: i) }
                }
                lots[t.ticker] = list
                let consumed = t.quantity - max(remaining, 0)
                if remaining > 1e-9 { ledger.oversells.append(PfOversell(ticker: t.ticker, day: t.day, missingQuantity: remaining)) }
                guard consumed > 0 else { continue }
                let netProceeds = t.gross - t.fee
                let netProceedsBase = toBase(netProceeds, t.currency, t.day)
                for p in pieces {
                    let part = p.take / t.quantity
                    // Себестоимость пересчитана в валюту сделки продажи, если у партии другая валюта.
                    let costInSellCur = p.lot.currency == t.currency ? p.txn
                        : (fx.convert(p.txn, from: p.lot.currency, to: t.currency, on: t.day) ?? p.txn)
                    ledger.gains.append(PfRealizedGain(
                        ticker: t.ticker, sellId: t.id, sellDay: t.day,
                        buyDay: method == .average ? nil : p.lot.day,
                        quantity: p.take, currency: t.currency,
                        proceeds: netProceeds * part, cost: costInSellCur,
                        proceedsBase: netProceedsBase * part, costBase: p.base))
                }
            case .dividend:
                ledger.dividends.append(PfDividendRecord(
                    id: t.id, ticker: t.ticker, day: t.day, currency: t.currency,
                    gross: t.gross, withholding: t.tax, fee: t.fee,
                    grossBase: toBase(t.gross, t.currency, t.day),
                    withholdingBase: toBase(t.tax, t.currency, t.day),
                    netBase: toBase(t.gross - t.tax - t.fee, t.currency, t.day)))
            }
        }
        for (ticker, list) in lots {
            for l in list where l.qty > 1e-9 {
                ledger.openLots.append(PfOpenLot(id: l.id, ticker: ticker, openDay: l.day, quantity: l.qty, currency: l.currency,
                                                 costTxn: l.costTxn, costBase: l.costBase, costQuote: l.costQuote))
            }
        }
        ledger.openLots.sort { ($0.ticker, $0.openDay) < ($1.ticker, $1.openDay) }
        return ledger
    }
}

// MARK: Правка количества и доходность за период

extension PfCalc {
    /// Сделка, которая приводит количество бумаги к `newQuantity`, не трогая остальную историю:
    /// больше — покупка, меньше — продажа, обе по средней цене позиции (результат продажи ≈ 0).
    static func adjustmentTransaction(ticker: String, indexId: String, currentQuantity: Double, newQuantity: Double,
                                      avgCost: Double, currency: String, day: String) -> MyPortfolio.Transaction? {
        let diff = newQuantity - currentQuantity
        guard abs(diff) > 1e-9, newQuantity >= 0, let date = PfDay.date(day) else { return nil }
        return MyPortfolio.Transaction(ticker: ticker, indexId: indexId, type: diff > 0 ? .buy : .sell, date: date,
                                       quantity: abs(diff), price: avgCost, currency: currency, ref: "adjust")
    }
}

/// Период для цвета плиток карты портфеля.
enum PfMapPeriod: String, CaseIterable, Identifiable {
    case day = "1D", week = "1W", month = "1M", quarter = "3M", ytd = "YTD", year = "1Y", total = "ALL"
    var id: String { rawValue }

    /// Насыщенность цвета (в процентах).
    var cap: Double {
        switch self {
        case .day: return 3
        case .week: return 5
        case .month: return 10
        case .quarter: return 15
        case .ytd, .year: return 30
        case .total: return 40
        }
    }

    /// Изменение цены в % за период по дневным закрытиям (даты "yyyy-MM-dd" по возрастанию).
    /// `total` здесь не считается (это результат позиции) — вернётся nil.
    func percent(closes: [DailyClose], today: String = PfDay.today) -> Double? {
        guard let last = closes.last, last.close > 0 else { return nil }
        let ref: Double?
        switch self {
        case .total: return nil
        case .day:
            ref = closes.count > 1 ? closes[closes.count - 2].close : nil
        case .ytd:
            let year = String(today.prefix(4))
            ref = closes.last(where: { $0.date < year + "-01-01" })?.close ?? closes.first(where: { $0.date >= year + "-01-01" })?.close
        default:
            let days: Int = self == .week ? 7 : (self == .month ? 30 : (self == .quarter ? 91 : 365))
            guard let end = PfDay.date(last.date) else { return nil }
            let from = PfDay.string(end.addingTimeInterval(-Double(days) * 86400))
            if let r = closes.last(where: { $0.date <= from }) { ref = r.close }
            else if let f = closes.first, f.date <= PfDay.string(end.addingTimeInterval(-Double(days - 5) * 86400)) { ref = f.close }
            else { ref = nil }   // истории не хватает до начала периода
        }
        guard let ref, ref > 0 else { return nil }
        return (last.close / ref - 1) * 100
    }
}
