import Foundation

// Ядро импорта CSV: чтение таблицы, числа, даты, черновик сделок, сопоставление тикеров, поиск дублей.
// Всё — чистые функции (покрыто тестами). Тексты файлов — только данные.

// MARK: Чтение CSV

enum PfCSVReader {
    /// Разделитель по первым строкам (запятая, точка с запятой, табуляция); кавычки учитываются.
    static func detectDelimiter(_ text: String) -> Character {
        let candidates: [Character] = [",", ";", "\t"]
        var counts: [Character: Int] = [",": 0, ";": 0, "\t": 0]
        var quoted = false
        var lines = 0
        for ch in text {
            if ch == "\"" { quoted.toggle() }
            else if !quoted {
                if ch == "\n" { lines += 1; if lines >= 25 { break } }
                else if counts[ch] != nil { counts[ch]! += 1 }
            }
        }
        var best: Character = ","
        for c in candidates where counts[c]! > counts[best]! { best = c }
        return best
    }

    /// Строки таблицы. Понимает BOM, \r\n, кавычки и переводы строк внутри кавычек. Пустые строки пропускает.
    static func rows(_ raw: String, delimiter: Character? = nil) -> [[String]] {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let d = delimiter ?? detectDelimiter(text)
        var rows: [[String]] = []
        var row: [String] = []
        var cur = ""
        var quoted = false
        var wasQuoted = false
        let chars = Array(text)
        var i = 0
        func endField() { row.append(wasQuoted ? cur : cur.trimmingCharacters(in: .whitespaces)); cur = ""; wasQuoted = false }
        func endRow() {
            endField()
            if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
            row = []
        }
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { cur.append("\""); i += 1 } else { quoted = false }
                } else { cur.append(c) }
            } else if c == "\"" { quoted = true; wasQuoted = true }
            else if c == d { endField() }
            else if c == "\n" { endRow() }
            else { cur.append(c) }
            i += 1
        }
        if !cur.isEmpty || !row.isEmpty || wasQuoted { endRow() }
        return rows.map { $0.map { $0.trimmingCharacters(in: .whitespaces) } }
    }
}

// MARK: Числа

enum PfNumber {
    /// Число из текста брокера: "$1,234.56", "(1.234,56)", "USD 145.20", "-3,5", "€ 12,50", "−4".
    /// `decimal` — какой знак считать десятичным, если по записи не понять ("1,234": тысяча или 1,234?).
    static func parse(_ raw: String, decimal: Character? = nil) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") { negative = true; s = String(s.dropFirst().dropLast()) }
        s = s.replacingOccurrences(of: "\u{2212}", with: "-").replacingOccurrences(of: "\u{00A0}", with: " ")
        // Оставляем цифры, точку, запятую, минус и плюс.
        var core = ""
        for ch in s where ch.isNumber && ch.isASCII || ch == "." || ch == "," || ch == "-" || ch == "+" || ch == "'" {
            core.append(ch)
        }
        guard core.contains(where: { $0.isNumber }) else { return nil }
        // Буквы внутри числа ("1e5") не поддерживаем; валюта-префикс уже отброшена.
        if core.hasPrefix("-") || core.hasSuffix("-") { negative.toggle() }
        core = core.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "'", with: "")
        let commas = core.filter { $0 == "," }.count
        let dots = core.filter { $0 == "." }.count
        var normalized = core
        if commas > 0 && dots > 0 {
            let lastComma = core.lastIndex(of: ",")!, lastDot = core.lastIndex(of: ".")!
            if lastComma > lastDot {   // 1.234,56
                normalized = core.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            } else {                   // 1,234.56
                normalized = core.replacingOccurrences(of: ",", with: "")
            }
        } else if commas > 0 {
            normalized = resolveSingle(core, sep: ",", count: commas, decimal: decimal)
        } else if dots > 0 {
            normalized = resolveSingle(core, sep: ".", count: dots, decimal: decimal)
        }
        guard let v = Double(normalized) else { return nil }
        return negative ? -v : v
    }

    private static func resolveSingle(_ core: String, sep: Character, count: Int, decimal: Character?) -> String {
        if count > 1 { return core.replacingOccurrences(of: String(sep), with: "") }          // 1,234,567
        let parts = core.split(separator: sep, omittingEmptySubsequences: false)
        let tail = parts.last.map(String.init) ?? ""
        if tail.count == 3 && parts[0].count <= 3 && !parts[0].isEmpty {                       // "1,234": неоднозначно
            if let decimal { return decimal == sep ? core.replacingOccurrences(of: String(sep), with: ".") : core.replacingOccurrences(of: String(sep), with: "") }
            return sep == "," ? core.replacingOccurrences(of: ",", with: "") : core         // запятая — тысячи, точка — десятичная
        }
        return core.replacingOccurrences(of: String(sep), with: ".")
    }

    /// Трёхбуквенный код валюты в начале или конце текста ("USD 145.20", "12,50 EUR"); иначе символ ($, €, £).
    static func currency(in raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = PfRegex.groups("^-?\\(?([A-Z]{3})\\b", s) ?? PfRegex.groups("\\b([A-Z]{3})\\)?$", s) { return m[0] }
        if s.contains("$") { return "USD" }
        if s.contains("€") { return "EUR" }
        if s.contains("£") { return "GBP" }
        return nil
    }
}

enum PfRegex {
    /// Группы захвата первого совпадения (без полного совпадения) или nil.
    static func groups(_ pattern: String, _ s: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range) else { return nil }
        return (1..<max(m.numberOfRanges, 1)).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }
}

// MARK: Даты

enum PfDateOrder: String, CaseIterable, Identifiable {
    case auto, dayFirst, monthFirst
    var id: String { rawValue }
}

enum PfDates {
    /// День "yyyy-MM-dd" из записи брокера. Понимает 2024-03-05, 2024-03-05T10:00:00Z, 20240305, 05-03-2024,
    /// 05.03.2024, 03/15/2024, "03/15/2024 as of 03/14/2024" (берёт дату «as of»), "5/3/24".
    static func day(_ raw: String, order: PfDateOrder = .auto) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: " as of ", options: .caseInsensitive) { s = String(s[r.upperBound...]) }
        if let g = PfRegex.groups("^(\\d{4})[-/.](\\d{1,2})[-/.](\\d{1,2})(?!\\d)", s) { return make(g[0], g[1], g[2]) }
        if let g = PfRegex.groups("^(\\d{4})(\\d{2})(\\d{2})(?!\\d)", s) { return make(g[0], g[1], g[2]) }
        if let g = PfRegex.groups("^(\\d{1,2})[-/.](\\d{1,2})[-/.](\\d{4})(?!\\d)", s) { return ambiguous(g[0], g[1], g[2], order) }
        if let g = PfRegex.groups("^(\\d{1,2})[-/.](\\d{1,2})[-/.](\\d{2})(?!\\d)", s) { return ambiguous(g[0], g[1], "20" + g[2], order) }
        return nil
    }

    private static func ambiguous(_ a: String, _ b: String, _ y: String, _ order: PfDateOrder) -> String? {
        guard let x = Int(a), let z = Int(b) else { return nil }
        switch order {
        case .dayFirst: return make(y, b, a)
        case .monthFirst: return make(y, a, b)
        case .auto:
            if x > 12 { return make(y, b, a) }
            if z > 12 { return make(y, a, b) }
            return make(y, b, a)     // без подсказки считаем «день-месяц»: так пишут в Европе
        }
    }

    private static func make(_ y: String, _ m: String, _ d: String) -> String? {
        guard let yy = Int(y), let mm = Int(m), let dd = Int(d), (1...12).contains(mm), (1...31).contains(dd), yy > 1900 else { return nil }
        let s = String(format: "%04d-%02d-%02d", yy, mm, dd)
        return PfDay.string(PfDay.date(s) ?? Date.distantPast) == s ? s : nil   // отсекает 31 февраля
    }

    /// По набору записей понять порядок день/месяц: если где-то первое число больше 12 — день первым, если второе — месяц первым.
    static func inferOrder(_ samples: [String]) -> PfDateOrder {
        var dayFirst = false, monthFirst = false
        for s in samples {
            let t = s.components(separatedBy: " as of ").last ?? s
            guard let g = PfRegex.groups("^(\\d{1,2})[-/.](\\d{1,2})[-/.]\\d{2,4}", t), let a = Int(g[0]), let b = Int(g[1]) else { continue }
            if a > 12 { dayFirst = true }
            if b > 12 { monthFirst = true }
        }
        return dayFirst && !monthFirst ? .dayFirst : (monthFirst && !dayFirst ? .monthFirst : .auto)
    }
}

// MARK: Таблица и заголовки

struct PfTable {
    var rows: [[String]]

    init(rows: [[String]]) { self.rows = rows }
    init(text: String) { self.rows = PfCSVReader.rows(text) }

    static func normalize(_ s: String) -> String {
        s.lowercased().folding(options: [.diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Номер строки заголовка: первая из первых 40, где встречаются все слова `needs` (подстрока в какой-то ячейке).
    func headerIndex(needs: [String]) -> Int? {
        for (i, r) in rows.prefix(40).enumerated() {
            let cells = r.map(Self.normalize)
            if needs.allSatisfy({ n in cells.contains { $0.contains(n) } }) { return i }
        }
        return nil
    }
}

/// Заголовок: поиск колонки по возможным названиям (точное совпадение приоритетнее «содержит»).
struct PfHeader {
    let names: [String]
    init(_ row: [String]) { names = row.map(PfTable.normalize) }

    func col(_ options: String...) -> Int? { col(options) }
    func col(_ options: [String]) -> Int? {
        for o in options { if let i = names.firstIndex(of: o) { return i } }
        for o in options { if let i = names.firstIndex(where: { !$0.isEmpty && $0.contains(o) }) { return i } }
        return nil
    }
}

extension Array where Element == String {
    subscript(safe i: Int?) -> String {
        guard let i, i >= 0, i < count else { return "" }
        return self[i]
    }
}

// MARK: Черновик импорта

struct PfImportRow: Identifiable, Equatable {
    var line: Int                   // номер строки в файле (с 1)
    var type: PfTxType
    var day: String
    var symbol = ""                 // тикер у брокера
    var isin = ""
    var name = ""
    var quantity: Double
    var price: Double
    var currency: String?
    var fee = 0.0
    var tax = 0.0
    var ref = ""                    // номер сделки у брокера
    var note = ""                   // например, «налог пока не сопоставлен»

    /// Устойчивый номер строки: один и тот же при каждом разборе того же файла (на нём держатся ручные выборы и исключения).
    var id: String { "\(line)|\(type.rawValue)|\(day)|\(quantity)|\(price)|\(symbol)|\(isin)|\(ref)" }
}

struct PfImportDraft {
    var brokerId: String
    var rows: [PfImportRow] = []
    var skipped: [(line: Int, reason: String)] = []
    /// Валюта для строк без своей валюты (если формат её подразумевает, например USD у Robinhood).
    var defaultCurrency: String?
    /// Точка с запятой и запятая как десятичный знак: подсказка для чисел.
    var noCurrencyRows: Int { rows.filter { $0.currency == nil }.count }
}

protocol PfBrokerParser {
    static var id: String { get }
    static var title: String { get }
    /// Насколько таблица похожа на этот формат: 0 — совсем не похожа.
    static func score(_ table: PfTable) -> Int
    static func parse(_ table: PfTable) -> PfImportDraft
}

// MARK: Тикеры

struct PfResolved: Equatable {
    var ticker: String
    var indexId: String
    var name: String
    var verified: Bool          // нашли в нашем каталоге (а не взяли как напечатано)
}

enum PfTickerResolver {
    private static let noise: Set<String> = [
        "inc", "incorporated", "corp", "corporation", "co", "company", "plc", "ltd", "limited", "ag", "sa", "se", "nv", "bv", "spa", "oyj",
        "ab", "asa", "as", "the", "holdings", "holding", "group", "class", "cl", "a", "b", "c", "ord", "adr", "sh", "shs", "registered",
        "common", "stock", "de", "cv", "sab", "and", "&", "usd", "eur", "new", "reg", "vtg", "pref", "preferred"]

    static func tokens(_ name: String) -> [String] {
        let cleaned = PfTable.normalize(name)
            .replacingOccurrences(of: "[^a-z0-9& ]", with: " ", options: .regularExpression)
        return cleaned.split(separator: " ").map(String.init).filter { !noise.contains($0) }
    }

    /// Находит тикер: сначала запомненные соответствия, потом тикер у брокера, потом по названию.
    /// `learned` — словарь «ISIN или тикер брокера → наш тикер», который накапливается после ручного выбора.
    static func resolve(symbol: String, isin: String, name: String, catalog: [PfCatalogEntry],
                        learned: [String: String]) -> PfResolved? {
        let byTicker = Dictionary(catalog.map { ($0.t.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        func found(_ t: String, verified: Bool = true) -> PfResolved? {
            if let e = byTicker[t.uppercased()] { return PfResolved(ticker: e.t, indexId: e.i, name: e.n, verified: true) }
            return nil
        }
        for key in [isin, symbol.uppercased()] where !key.isEmpty {
            if let t = learned[key] {
                return found(t) ?? PfResolved(ticker: t, indexId: "", name: name, verified: false)
            }
        }
        let sym = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        if !sym.isEmpty {
            var variants = [sym, sym.replacingOccurrences(of: " ", with: "-"), sym.replacingOccurrences(of: ".", with: "-")]
            // «BRK.B» → «BRK-B»; но «SAN.MC» остаётся как есть.
            if let r = sym.range(of: ".") , sym[r.upperBound...].count == 1 { variants.append(sym.replacingCharacters(in: r, with: "-")) }
            for v in variants { if let r = found(v) { return r } }
            // Тикер без суффикса биржи («SAN» → «SAN.MC»), если он однозначен.
            let withSuffix = catalog.filter { $0.t.uppercased().hasPrefix(sym + ".") }
            if withSuffix.count == 1, let e = withSuffix.first { return PfResolved(ticker: e.t, indexId: e.i, name: e.n, verified: true) }
        }
        let want = tokens(name)
        if !want.isEmpty {
            var best: [PfCatalogEntry] = []
            for e in catalog {
                let have = tokens(e.n)
                if have == want { best.append(e) }
            }
            if best.isEmpty {
                // «APPLE INC» против «Apple»: все слова короткого названия входят в длинное, и их не меньше одного значимого.
                for e in catalog {
                    let have = tokens(e.n)
                    guard !have.isEmpty else { continue }
                    let (short, long) = have.count <= want.count ? (have, want) : (want, have)
                    if Set(short).isSubset(of: Set(long)) && (short.count >= 2 || short[0].count >= 5) && abs(have.count - want.count) <= 2 { best.append(e) }
                }
            }
            if best.count == 1, let e = best.first { return PfResolved(ticker: e.t, indexId: e.i, name: e.n, verified: true) }
        }
        // Тикер у брокера есть, но его нет в каталоге: берём как напечатано (цена может не загрузиться).
        if !sym.isEmpty, isin.isEmpty { return PfResolved(ticker: sym, indexId: "", name: name, verified: false) }
        return nil
    }

    /// Валюта по суффиксу биржи ("SAN.MC" → EUR), если в файле её нет.
    static func currency(forSymbol symbol: String) -> String? {
        let s = symbol.uppercased()
        guard let dot = s.lastIndex(of: ".") else { return nil }
        let suffix = String(s[s.index(after: dot)...])
        let map: [String: String] = ["MC": "EUR", "DE": "EUR", "F": "EUR", "PA": "EUR", "MI": "EUR", "AS": "EUR", "BR": "EUR", "LS": "EUR",
                                      "HE": "EUR", "VI": "EUR", "IR": "EUR", "L": "GBP", "SW": "CHF", "ST": "SEK", "CO": "DKK", "OL": "NOK",
                                      "WA": "PLN", "TO": "CAD", "AX": "AUD", "HK": "HKD", "T": "JPY", "SI": "SGD"]
        return map[suffix]
    }
}

// MARK: План импорта: дубли и итоги

enum PfImportStatus: Equatable {
    case ready
    case duplicate
    case needsTicker
    case invalid(String)
}

struct PfPlannedRow: Identifiable {
    var row: PfImportRow
    var resolved: PfResolved?
    var currency: String
    var status: PfImportStatus
    var id: String { row.id }

    var transaction: MyPortfolio.Transaction? {
        guard let resolved, let date = PfDay.date(row.day) else { return nil }
        return MyPortfolio.Transaction(ticker: resolved.ticker, indexId: resolved.indexId, type: row.type, date: date,
                                       quantity: row.quantity, price: row.price, currency: currency, fee: row.fee, tax: row.tax, ref: row.ref)
    }
}

enum PfImportPlanner {
    /// Подпись сделки для поиска дублей (округление, чтобы 10.0 и 10.00000001 совпали).
    static func signature(type: PfTxType, ticker: String, day: String, quantity: Double, price: Double) -> String {
        func r(_ v: Double) -> String { String(format: "%.4f", v) }
        return "\(type.rawValue)|\(ticker.uppercased())|\(day)|\(r(quantity))|\(r(price))"
    }

    /// Готовит строки к импорту: сопоставляет тикеры, подставляет валюту, помечает дубли.
    /// Дубль — совпал номер сделки у брокера или совпала подпись; одинаковые строки внутри файла считаются отдельными
    /// сделками, но из них пропускается столько, сколько таких уже есть в портфеле.
    static func plan(draft: PfImportDraft, existing: [MyPortfolio.Transaction], catalog: [PfCatalogEntry],
                     learned: [String: String], fallbackCurrency: String,
                     manual: [String: PfResolved] = [:]) -> [PfPlannedRow] {
        var existingRefs = Set(existing.map(\.ref).filter { !$0.isEmpty })
        var existingCount: [String: Int] = [:]
        for t in existing { existingCount[signature(type: t.type, ticker: t.ticker, day: t.day, quantity: t.quantity, price: t.price), default: 0] += 1 }
        var out: [PfPlannedRow] = []
        for var row in draft.rows {
            // Подсказка из файла: если в строке нет валюты — валюта по умолчанию формата, потом по суффиксу биржи, потом общая.
            let resolved = manual[row.id] ?? PfTickerResolver.resolve(symbol: row.symbol, isin: row.isin, name: row.name,
                                                                      catalog: catalog, learned: learned)
            let currency = row.currency ?? draft.defaultCurrency
                ?? PfTickerResolver.currency(forSymbol: resolved?.ticker ?? row.symbol) ?? fallbackCurrency
            if row.quantity <= 0 || row.price < 0 || PfDay.date(row.day) == nil {
                out.append(PfPlannedRow(row: row, resolved: resolved, currency: currency, status: .invalid("bad")))
                continue
            }
            guard let resolved else {
                out.append(PfPlannedRow(row: row, resolved: nil, currency: currency, status: .needsTicker))
                continue
            }
            row.currency = currency
            var status = PfImportStatus.ready
            if !row.ref.isEmpty, existingRefs.contains(row.ref) {
                status = .duplicate
            } else {
                let sig = signature(type: row.type, ticker: resolved.ticker, day: row.day, quantity: row.quantity, price: row.price)
                if let n = existingCount[sig], n > 0 { existingCount[sig] = n - 1; status = .duplicate }
            }
            if status == .ready, !row.ref.isEmpty { existingRefs.insert(row.ref) }
            out.append(PfPlannedRow(row: row, resolved: resolved, currency: currency, status: status))
        }
        return out
    }
}

/// Запомненные соответствия «ISIN / тикер брокера → наш тикер».
enum PfLearnedTickers {
    private static let key = "pfLearnedTickers"
    static func load(_ defaults: UserDefaults = .standard) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }
    static func remember(_ pairs: [String: String], _ defaults: UserDefaults = .standard) {
        var all = load(defaults)
        for (k, v) in pairs where !k.isEmpty { all[k] = v }
        defaults.set(all, forKey: key)
    }
}
