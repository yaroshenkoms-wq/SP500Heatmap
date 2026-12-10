import Foundation

// Налоговый расчёт портфеля: чистые функции без сети и интерфейса.
// Партии берутся из PfLedger.build (fifo / average / lifo) в ВАЛЮТЕ СТРАНЫ: себестоимость по курсу дня покупки,
// выручка по курсу дня продажи. Только для GB партии считает свой сопоставитель (same-day / 30 дней / пул).
// Справочный расчёт: не налоговая консультация.

struct TaxSettings: Equatable {
    /// BR: "b3" | "abroad"; IT: "administered" | "declarative".
    var channel: String?
    /// Ставка пользователя: US — обычная (для краткосрочных), CA/AU/MX — предельная.
    var userRate: Double?
    var usStatus = "single"
    /// US: ваш прочий налогооблагаемый доход (для ставки на долгосрочный прирост).
    var usIncome = 60000.0
    /// GB: 0 — базовая, 1 — высшая, 2 — дополнительная ставка.
    var gbBand = 0
}

enum TaxRule: String { case lot, sameDay, thirtyDay, pool }

struct TaxDisposal: Identifiable, Equatable {
    var id = UUID()
    var ticker: String
    var sellId: UUID
    var sellDay: String
    var buyDay: String?
    var quantity: Double
    var proceeds: Double          // в валюте отчёта
    var cost: Double
    var rule: TaxRule = .lot
    /// GB: день покупки, с которой сделка сопоставлена по правилам «в тот же день / 30 дней».
    var matchedBuyDay: String? { rule == .sameDay || rule == .thirtyDay ? buyDay : nil }
    var gain: Double { proceeds - cost }
    var holdingDays: Int? { buyDay.flatMap { TaxYear.days(from: $0, to: sellDay) }.flatMap { $0 >= 0 ? $0 : nil } }
}

struct TaxDividend: Identifiable, Equatable {
    var id: UUID
    var ticker: String
    var day: String
    var gross: Double
    var withheld: Double
}

struct TaxOpenLot: Equatable {
    var ticker: String
    var openDay: String?
    var quantity: Double
    var cost: Double
}

struct TaxBuy: Equatable { var ticker: String; var day: String }

struct TaxData {
    var disposals: [TaxDisposal] = []
    var dividends: [TaxDividend] = []
    var openLots: [TaxOpenLot] = []
    var buys: [TaxBuy] = []
    var missingFX = false
    var oversold = false
}

struct TaxNote: Equatable, Identifiable {
    var key: String
    var money: [Double] = []
    var ints: [Int] = []
    var id: String { key }
}

struct TaxResult: Equatable {
    var net = 0.0                 // итоговый прирост/убыток
    var gains = 0.0               // сумма прибылей
    var losses = 0.0              // сумма убытков (положительное число)
    var shortTerm: Double?
    var longTerm: Double?
    var allowanceUsed = 0.0
    var taxableGains = 0.0
    var gainsTax = 0.0
    var divGross = 0.0
    var divWithheld = 0.0
    var divTax = 0.0              // местный налог на дивиденды до зачёта
    var credit = 0.0              // зачёт удержанного
    var excessWithheld = 0.0      // удержано сверх зачёта
    var divDue: Double { max(0, divTax - credit) }
    var totalTax = 0.0
    var carryLoss = 0.0
    var lossDeduction: Double?
    var notes: [TaxNote] = []
}

struct TaxFlag: Equatable, Identifiable {
    enum Kind: String { case washLoss, gbMatch }
    var disposalId: UUID
    var kind: Kind
    var otherDay: String
    var id: UUID { disposalId }
}

struct TaxSellNow: Identifiable, Equatable {
    var ticker: String
    var value: Double
    var gain: Double
    var tax: Double
    var id: String { ticker }
}

enum TaxEngine {
    // MARK: Подготовка данных

    static func prepare(transactions: [MyPortfolio.Transaction], country: TaxCountry?, base: PfBase, fx: PfFX) -> TaxData {
        let lotMethod: PfLotMethod
        switch country?.lot {
        case "average": lotMethod = .average
        case "lifo": lotMethod = .lifo
        default: lotMethod = .fifo
        }
        let cur = country.flatMap { PfBase(rawValue: $0.cur) } ?? base
        let ledger = PfLedger.build(transactions: transactions, method: lotMethod, base: cur, fx: fx)
        var data = TaxData()
        data.missingFX = ledger.missingFX
        data.oversold = !ledger.oversells.isEmpty
        data.dividends = ledger.dividends.map {
            TaxDividend(id: $0.id, ticker: $0.ticker, day: $0.day, gross: $0.grossBase, withheld: $0.withholdingBase)
        }
        data.buys = transactions.filter { $0.type == .buy }.map { TaxBuy(ticker: $0.ticker, day: $0.day) }
        if country?.lot == "gb" {
            let gb = gbMatch(transactions: transactions, fx: fx, currency: cur.rawValue)
            data.disposals = gb.disposals
            data.openLots = gb.pools
            data.missingFX = data.missingFX || gb.missingFX
        } else {
            data.disposals = ledger.gains.map {
                TaxDisposal(ticker: $0.ticker, sellId: $0.sellId, sellDay: $0.sellDay, buyDay: $0.buyDay, quantity: $0.quantity,
                            proceeds: $0.proceedsBase, cost: $0.costBase)
            }
            data.openLots = ledger.openLots.map {
                TaxOpenLot(ticker: $0.ticker, openDay: lotMethod == .average ? nil : $0.openDay, quantity: $0.quantity, cost: $0.costBase)
            }
        }
        return data
    }

    // MARK: Великобритания: same-day / 30 дней / пул Section 104

    static func gbMatch(transactions: [MyPortfolio.Transaction], fx: PfFX, currency: String)
        -> (disposals: [TaxDisposal], pools: [TaxOpenLot], missingFX: Bool) {
        var missing = false
        func conv(_ a: Double, _ c: String, _ d: String) -> Double {
            if let v = fx.convert(a, from: c, to: currency, on: d) { return v }
            missing = true; return a
        }
        struct Buy { var day: String; var qty: Double; var cost: Double; var unmatched: Double }
        struct Sell { var id: UUID; var day: String; var qty: Double; var proceeds: Double; var remaining: Double }
        var disposals: [TaxDisposal] = []
        var pools: [TaxOpenLot] = []
        let ordered = PfCalc.ordered(transactions)
        for ticker in Set(ordered.map(\.ticker)).sorted() {
            var buys: [Buy] = []
            var sells: [Sell] = []
            for t in ordered where t.ticker == ticker {
                if t.type == .buy {
                    buys.append(Buy(day: t.day, qty: t.quantity, cost: conv(t.gross + t.fee, t.currency, t.day), unmatched: t.quantity))
                } else if t.type == .sell, t.quantity > 0 {
                    sells.append(Sell(id: t.id, day: t.day, qty: t.quantity, proceeds: conv(t.gross - t.fee, t.currency, t.day), remaining: t.quantity))
                }
            }
            func emit(_ s: Sell, _ qty: Double, _ cost: Double, _ rule: TaxRule, _ buyDay: String?) {
                disposals.append(TaxDisposal(ticker: ticker, sellId: s.id, sellDay: s.day, buyDay: buyDay, quantity: qty,
                                             proceeds: s.proceeds * qty / s.qty, cost: cost, rule: rule))
            }
            // 1) в тот же день
            for si in sells.indices {
                for bi in buys.indices where buys[bi].day == sells[si].day && buys[bi].unmatched > 1e-12 && sells[si].remaining > 1e-12 {
                    let take = min(buys[bi].unmatched, sells[si].remaining)
                    emit(sells[si], take, buys[bi].cost * take / buys[bi].qty, .sameDay, buys[bi].day)
                    buys[bi].unmatched -= take; sells[si].remaining -= take
                }
            }
            // 2) покупки в следующие 30 дней
            for si in sells.indices {
                let limit = TaxYear.shift(sells[si].day, days: 30)
                for bi in buys.indices where buys[bi].day > sells[si].day && buys[bi].day <= limit
                    && buys[bi].unmatched > 1e-12 && sells[si].remaining > 1e-12 {
                    let take = min(buys[bi].unmatched, sells[si].remaining)
                    emit(sells[si], take, buys[bi].cost * take / buys[bi].qty, .thirtyDay, buys[bi].day)
                    buys[bi].unmatched -= take; sells[si].remaining -= take
                }
            }
            // 3) пул Section 104: хронологически, покупки (непарные остатки) входят в пул, продажи берут среднюю
            enum Ev { case buy(Int), sell(Int) }
            var events: [(String, Int, Ev)] = []
            for i in buys.indices where buys[i].unmatched > 1e-12 { events.append((buys[i].day, 0, .buy(i))) }
            for i in sells.indices where sells[i].remaining > 1e-12 { events.append((sells[i].day, 1, .sell(i))) }
            events.sort { ($0.0, $0.1) < ($1.0, $1.1) }
            var poolQty = 0.0, poolCost = 0.0
            for (_, _, e) in events {
                switch e {
                case .buy(let i):
                    poolQty += buys[i].unmatched
                    poolCost += buys[i].cost * buys[i].unmatched / buys[i].qty
                case .sell(let i):
                    let take = min(sells[i].remaining, poolQty)
                    guard take > 1e-12 else { continue }
                    let cost = poolCost * take / poolQty
                    emit(sells[i], take, cost, .pool, nil)
                    poolQty -= take; poolCost -= cost
                }
            }
            if poolQty > 1e-9 { pools.append(TaxOpenLot(ticker: ticker, openDay: nil, quantity: poolQty, cost: poolCost)) }
        }
        return (disposals, pools, missing)
    }

    // MARK: Расчёт налога

    static func brackets(_ tax: Double, _ b: [[Double?]]) -> Double {
        var result = 0.0, lower = 0.0
        for row in b {
            let rate = row[1] ?? 0
            let upper = row[0] ?? Double.infinity
            if tax > lower { result += (min(tax, upper) - lower) * rate }
            lower = upper
            if tax <= upper { break }
        }
        return result
    }

    /// Налог на сумму `amount`, лежащую «поверх» дохода `start`, по трём ставкам долгосрочного прироста.
    static func stacked(_ amount: Double, start: Double, thresholds: [Double?], rates: [Double]) -> Double {
        guard amount > 0, rates.count == 3, thresholds.count >= 2 else { return 0 }
        let t0 = thresholds[0] ?? .infinity, t1 = thresholds[1] ?? .infinity
        var rest = amount, pos = max(start, 0), tax = 0.0
        for (limit, rate) in [(t0, rates[0]), (t1, rates[1]), (Double.infinity, rates[2])] where rest > 0 {
            guard pos < limit else { continue }
            let part = min(rest, limit - pos)
            tax += part * rate; rest -= part; pos += part
        }
        return tax
    }

    static func compute(_ c: TaxCountry, _ s: TaxSettings, disposals: [TaxDisposal], dividends: [TaxDividend]) -> TaxResult {
        var r = TaxResult()
        r.gains = disposals.reduce(0) { $0 + max($1.gain, 0) }
        r.losses = disposals.reduce(0) { $0 + max(-$1.gain, 0) }
        r.net = r.gains - r.losses
        r.divGross = dividends.reduce(0) { $0 + $1.gross }
        r.divWithheld = dividends.reduce(0) { $0 + $1.withheld }
        let D = r.divGross
        let userRate = s.userRate ?? c.userField?.default
        var divTax = 0.0

        switch c.kind {
        case "savings":
            let cap = c.lossIncomeCap ?? 0
            let bs = c.brackets ?? []
            if r.net < 0 {
                let off = min(-r.net, cap * D)
                r.carryLoss = -r.net - off
                divTax = brackets(D - off, bs)
                if off > 0 { r.notes.append(TaxNote(key: "note.es.lossVsDividends", money: [off])) }
            } else {
                r.taxableGains = r.net
                r.gainsTax = brackets(r.net, bs)
                divTax = brackets(r.net + D, bs) - r.gainsTax
            }
        case "flat":
            let rate = c.rate ?? 0
            var net = 0.0
            for d in disposals {
                var g = d.gain
                if g > 0, let tiers = c.holdExcl, let days = d.holdingDays {
                    let years = Double(days) / 365.25
                    if let t = tiers.last(where: { years >= $0[0] }) { g *= 1 - t[1] }
                }
                net += g
            }
            if net < 0 { r.carryLoss = -net }
            let taxable = max(net, 0)
            let allowG = min(c.allow ?? 0, taxable)
            r.allowanceUsed = allowG
            r.taxableGains = taxable
            r.gainsTax = (taxable - allowG) * rate
            let divAllowance = c.sharedAllow == true ? max((c.allow ?? 0) - allowG, 0) : (c.divAllow ?? 0)
            let divRate = c.divUserRate == true ? (userRate ?? rate) : rate
            let divTaxable = max(0, D - divAllowance)
            divTax = divTaxable * divRate
        case "us":
            let ord = s.userRate ?? c.defaultRate ?? 0.24
            let thr = c.ltStatus?.thresholds(s.usStatus) ?? []
            let rates = c.ltRates ?? []
            var st = 0.0, lt = 0.0
            for d in disposals { if (d.holdingDays ?? 0) > 365 { lt += d.gain } else { st += d.gain } }
            r.shortTerm = st; r.longTerm = lt
            var stTaxable = 0.0, ltTaxable = 0.0
            if st + lt < 0 {
                let loss = -(st + lt)
                let ded = min(c.lossCap ?? 0, loss)
                r.lossDeduction = ded
                r.carryLoss = loss - ded
                r.notes.append(TaxNote(key: "note.us.lossDeduction", money: [ded, ded * ord]))
            } else if st >= 0 && lt >= 0 { stTaxable = st; ltTaxable = lt }
            else if st >= 0 { stTaxable = st + lt }
            else { ltTaxable = lt + st }
            r.taxableGains = stTaxable + ltTaxable
            let start = s.usIncome + stTaxable
            r.gainsTax = stTaxable * ord + stacked(ltTaxable, start: start, thresholds: thr, rates: rates)
            divTax = stacked(D, start: start + ltTaxable, thresholds: thr, rates: rates)
        case "gb":
            let allowance = c.allow ?? 0
            r.allowanceUsed = min(allowance, max(r.net, 0))
            r.taxableGains = max(r.net - allowance, 0)
            if r.net < 0 { r.carryLoss = -r.net }
            let band = min(max(s.gbBand, 0), 2)
            let gRates = c.gbRates ?? [0, 0]
            r.gainsTax = r.taxableGains * (band == 0 ? gRates[0] : gRates[1])
            let dRates = c.divBands ?? [0, 0, 0]
            divTax = max(0, D - (c.divAllow ?? 0)) * dRates[band]
        case "inclusion":
            let rate = userRate ?? 0
            if r.net < 0 { r.carryLoss = -r.net }
            r.taxableGains = max(r.net, 0) * (c.incl ?? 1)
            r.gainsTax = r.taxableGains * rate
            divTax = D * rate
        case "au":
            let rate = s.userRate ?? ((c.options?.count ?? 0) > 2 ? c.options![2] : 0)
            let until = c.discountUntil.map { String(format: "%04d-%02d-%02d", $0[0], $0[1], $0[2]) } ?? "9999-12-31"
            var nd = 0.0, disc = 0.0, loss = 0.0
            for d in disposals {
                if d.gain < 0 { loss += -d.gain }
                else if (d.holdingDays ?? 0) > (c.discountDays ?? 365) && d.sellDay < until { disc += d.gain }
                else { nd += d.gain }
            }
            let fromND = min(loss, nd); nd -= fromND
            let fromD = min(loss - fromND, disc); disc -= fromD
            r.carryLoss = loss - fromND - fromD
            r.taxableGains = nd + disc * (1 - (c.discount ?? 0))
            r.gainsTax = r.taxableGains * rate
            divTax = D * rate
            if disposals.contains(where: { $0.sellDay >= until && $0.gain > 0 }) {
                r.notes.append(TaxNote(key: "note.au.reformSales"))
            }
        case "box3":
            r.notes.append(TaxNote(key: "note.nl.noGainsTax"))
        case "br":
            let rate = c.rate ?? 0
            if s.channel == "b3" {
                var months: [String: (sales: Double, gain: Double)] = [:]
                for d in disposals { let m = String(d.sellDay.prefix(7)); months[m, default: (0, 0)].sales += d.proceeds; months[m, default: (0, 0)].gain += d.gain }
                var carry = 0.0, tax = 0.0, taxable = 0.0
                for m in months.keys.sorted() {
                    let v = months[m]!
                    if v.sales <= (c.b3Exempt ?? 0) { continue }
                    let g = v.gain - carry
                    if g > 0 { tax += g * rate; taxable += g; carry = 0 } else { carry = -g }
                }
                r.carryLoss = carry
                r.taxableGains = taxable
                r.gainsTax = tax
                var groups: [String: Double] = [:]
                for d in dividends { groups[d.ticker + String(d.day.prefix(7)), default: 0] += d.gross }
                let over = groups.values.contains { $0 >= (c.divB3Allow ?? .infinity) }
                divTax = over ? D * (c.divB3Rate ?? 0) : 0
            } else {
                if r.net < 0 { r.carryLoss = -r.net }
                r.taxableGains = max(r.net, 0)
                r.gainsTax = r.taxableGains * rate
                divTax = D * rate
            }
        default: break
        }

        r.divTax = divTax
        // Зачёт удержанного: меньшее из уплаченного, предела договора и местного налога на этот дивиденд.
        var credit = 0.0
        if D > 0 && divTax > 0 {
            for d in dividends where d.withheld > 0 {
                var share = divTax * d.gross / D
                if let cb = c.creditBaseRate { share = min(share, d.gross * cb) }
                var limit = share
                if TaxTicker.country(d.ticker) != c.code, let cap = c.creditCap { limit = min(limit, d.gross * cap) }
                credit += min(d.withheld, limit)
            }
        }
        r.credit = credit
        r.excessWithheld = max(0, r.divWithheld - credit)
        r.totalTax = max(0, r.gainsTax + divTax - credit)
        return r
    }

    // MARK: Предупреждения по сделкам

    static func flags(country c: TaxCountry, disposals: [TaxDisposal], buys: [TaxBuy]) -> [TaxFlag] {
        guard let rule = c.loss else { return [] }
        var out: [TaxFlag] = []
        if rule.gb == true {
            for d in disposals { if let b = d.matchedBuyDay { out.append(TaxFlag(disposalId: d.id, kind: .gbMatch, otherDay: b)) } }
            return out
        }
        let before = rule.before ?? 0, after = rule.after ?? 0
        let months = rule.unit == "months"
        var seen = Set<UUID>()
        for d in disposals where d.gain < 0 && !seen.contains(d.sellId) {
            let from = TaxYear.shift(d.sellDay, months: months ? -before : 0, days: months ? 0 : -before)
            let to = TaxYear.shift(d.sellDay, months: months ? after : 0, days: months ? 0 : after)
            let hit = buys.filter { $0.ticker == d.ticker && $0.day >= from && $0.day <= to && !($0.day == d.buyDay && $0.day < d.sellDay) }
                .min { abs(TaxYear.days(from: $0.day, to: d.sellDay) ?? 0) < abs(TaxYear.days(from: $1.day, to: d.sellDay) ?? 0) }
            if let hit {
                seen.insert(d.sellId)
                out.append(TaxFlag(disposalId: d.id, kind: .washLoss, otherDay: hit.day))
            }
        }
        return out
    }

    // MARK: «Если продать сейчас»

    /// `values` — рыночная стоимость каждой позиции в валюте отчёта. Налог — прирост налога от продажи позиции целиком
    /// поверх уже реализованного за текущий налоговый год.
    static func sellNow(_ c: TaxCountry, _ s: TaxSettings, today: String, yearDisposals: [TaxDisposal], yearDividends: [TaxDividend],
                        lots: [TaxOpenLot], values: [String: Double]) -> [TaxSellNow] {
        let baseTax = compute(c, s, disposals: yearDisposals, dividends: yearDividends).totalTax
        var out: [TaxSellNow] = []
        for ticker in Set(lots.map(\.ticker)).sorted() {
            guard let value = values[ticker] else { continue }
            let mine = lots.filter { $0.ticker == ticker }
            let qty = mine.reduce(0) { $0 + $1.quantity }
            guard qty > 0 else { continue }
            let hypo = mine.map { l in
                TaxDisposal(ticker: ticker, sellId: UUID(), sellDay: today, buyDay: l.openDay, quantity: l.quantity,
                            proceeds: value * l.quantity / qty, cost: l.cost)
            }
            let gain = hypo.reduce(0) { $0 + $1.gain }
            let t = compute(c, s, disposals: yearDisposals + hypo, dividends: yearDividends).totalTax
            out.append(TaxSellNow(ticker: ticker, value: value, gain: gain, tax: t - baseTax))
        }
        return out.sorted { $0.value > $1.value }
    }

    // MARK: Нидерланды, Box 3

    struct Box3Result: Equatable {
        var value = 0.0
        var deemedReturn = 0.0
        var tax = 0.0
        var missing = 0
    }

    /// Оценка по стоимости портфеля на 1 января. `price(ticker, day)` — цена и валюта котировки на день.
    static func box3(_ c: TaxCountry, year: Int, transactions: [MyPortfolio.Transaction], fx: PfFX,
                     price: (String, String) -> (Double, String)?) -> Box3Result {
        var r = Box3Result()
        let day = String(format: "%04d-01-01", year)
        for ticker in Set(transactions.map(\.ticker)) {
            let q = PfCalc.quantity(of: ticker, in: transactions, upTo: day)
            guard q > 1e-9 else { continue }
            guard let (p, cur) = price(ticker, day), let v = fx.convert(p * q, from: cur, to: c.cur, on: day) else { r.missing += 1; continue }
            r.value += v
        }
        r.deemedReturn = max(0, r.value - (c.allow ?? 0)) * (c.box3Return ?? 0)
        r.tax = r.deemedReturn * (c.rate ?? 0)
        return r
    }

    // MARK: Пороги деклараций

    enum ReportStatus: Equatable { case required, below, info }

    static func reportStatus(_ rule: TaxReportRule, valueInRuleCurrency v: Double) -> ReportStatus {
        guard let thr = rule.thr else { return .info }
        return v >= thr ? .required : .below
    }
}
