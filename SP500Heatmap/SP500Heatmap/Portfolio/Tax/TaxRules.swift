import Foundation

// Налоги портфеля: правила стран. Читаются ТОЛЬКО из TaxRules.json (его собирает tools/build_tax_bundle.py
// из data/tax/tax_rules.json). Ни ставок, ни порогов в коде нет.

struct TaxRelDate: Codable, Equatable {
    var m: Int
    var d: Int
    /// Лет после метки налогового года (года начала).
    var yo: Int
    func day(forYear year: Int) -> String { String(format: "%04d-%02d-%02d", year + yo, m, d) }
}

struct TaxFiling: Codable, Equatable {
    var to: TaxRelDate
    var ext: TaxRelDate?
    var approx: Bool?
}

struct TaxReportRule: Codable, Equatable, Identifiable {
    var name: String
    var to: TaxRelDate
    var from: TaxRelDate?
    var ext: TaxRelDate?
    var thr: Double?
    var cur: String?
    var approx: Bool?
    /// "cost" — порог сравнивается с себестоимостью, а не с рыночной стоимостью.
    var basis: String?
    var any_time: Bool?
    var id: String { name }
}

struct TaxLossWindow: Codable, Equatable {
    var before: Int?
    var after: Int?
    var unit: String?
    var gb: Bool?
}

struct TaxUSStatusThresholds: Codable, Equatable {
    var single: [Double?]
    var mfj: [Double?]
    var hoh: [Double?]
    var mfs: [Double?]
    func thresholds(_ s: String) -> [Double?] {
        switch s { case "mfj": return mfj; case "hoh": return hoh; case "mfs": return mfs; default: return single }
    }
}

struct TaxUserField: Codable, Equatable {
    var `default`: Double
    var max: Double
}

struct TaxCountry: Codable, Equatable, Identifiable {
    var code: String
    var name: String
    var cur: String
    var conf: String
    var year: [Int]
    var kind: String            // savings | flat | us | gb | inclusion | au | box3 | br
    var lot: String             // fifo | average | lifo | gb
    var loss: TaxLossWindow?
    var channels: [String]?
    var carry: Int?
    var allow: Double?
    var divAllow: Double?
    var sharedAllow: Bool?
    var rate: Double?
    var incl: Double?
    var brackets: [[Double?]]?
    var ltRates: [Double]?
    var ltStatus: TaxUSStatusThresholds?
    var ordinary: [Double]?
    var defaultRate: Double?
    var lossCap: Double?
    var gbRates: [Double]?
    var divBands: [Double]?
    var box3Return: Double?
    var lossIncomeCap: Double?
    var holdExcl: [[Double]]?
    var creditBaseRate: Double?
    var ivafe: Double?
    var userField: TaxUserField?
    var discount: Double?
    var discountDays: Int?
    var discountUntil: [Int]?
    var options: [Double]?
    var b3Exempt: Double?
    var divB3Allow: Double?
    var divB3Rate: Double?
    var divUserRate: Bool?
    var creditCap: Double?
    var filing: TaxFiling
    var reports: [TaxReportRule]
    var warn: [String]
    var id: String { code }

    /// Мягкая метка надёжности: 0 — высокая, 1 — средняя, 2 — низкая.
    var confidenceLevel: Int {
        switch conf {
        case "high": return 0
        case "medium-high", "medium": return 1
        default: return 2
        }
    }
}

struct TaxBundle: Codable {
    var v: Int
    var built: String
    var countries: [String: TaxCountry]
}

enum TaxRules {
    /// Страны с правилами в порядке показа.
    static let order = ["ES", "US", "GB", "DE", "FR", "IT", "PT", "NL", "MX", "CA", "AU", "BR"]
    static let other = "OTHER"

    static func decode(_ data: Data) -> TaxBundle? {
        try? JSONDecoder().decode(TaxBundle.self, from: data)
    }

    static let bundle: TaxBundle? = {
        guard let url = Bundle.main.url(forResource: "TaxRules", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }()

    static func country(_ code: String) -> TaxCountry? { bundle?.countries[code] }

    /// Страна по региону устройства, если она из 12; иначе «Другая страна».
    static func defaultCode(region: String? = Locale.current.region?.identifier, bundle: TaxBundle? = TaxRules.bundle) -> String {
        if let region, bundle?.countries[region] != nil { return region }
        return other
    }
}

// MARK: Налоговый год

enum TaxYear {
    /// Начало года `year` (год начала) и конец (включительно), "yyyy-MM-dd".
    static func range(_ year: Int, start: [Int]) -> (from: String, to: String) {
        let m = start[0], d = start[1]
        let from = String(format: "%04d-%02d-%02d", year, m, d)
        if m == 1 && d == 1 { return (from, String(format: "%04d-12-31", year)) }
        // Конец — за день до начала следующего года.
        let next = String(format: "%04d-%02d-%02d", year + 1, m, d)
        let prev = PfDay.date(next).map { PfDay.string($0.addingTimeInterval(-86400)) } ?? next
        return (from, prev)
    }

    /// Налоговый год (год начала), в который попадает день `day`.
    static func year(containing day: String, start: [Int]) -> Int {
        let y = Int(day.prefix(4)) ?? 2000
        return day >= String(format: "%04d-%02d-%02d", y, start[0], start[1]) ? y : y - 1
    }

    static func label(_ year: Int, start: [Int]) -> String {
        if start[0] == 1 && start[1] == 1 { return String(year) }
        return String(format: "%d/%02d", year, (year + 1) % 100)
    }

    static func days(from a: String, to b: String) -> Int? {
        guard let x = PfDay.date(a), let y = PfDay.date(b) else { return nil }
        return Int((y.timeIntervalSince(x) / 86400).rounded())
    }

    /// Сдвиг дня на n месяцев/дней.
    static func shift(_ day: String, months: Int = 0, days: Int = 0) -> String {
        guard let d = PfDay.date(day) else { return day }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var r = cal.date(byAdding: .month, value: months, to: d) ?? d
        r = cal.date(byAdding: .day, value: days, to: r) ?? r
        return PfDay.string(r)
    }
}

/// Страна эмитента по суффиксу тикера Yahoo (без суффикса — США).
enum TaxTicker {
    static func country(_ ticker: String) -> String {
        guard let dot = ticker.lastIndex(of: ".") else { return "US" }
        switch ticker[ticker.index(after: dot)...].uppercased() {
        case "MC": return "ES"
        case "L": return "GB"
        case "DE", "F": return "DE"
        case "PA": return "FR"
        case "MI": return "IT"
        case "LS": return "PT"
        case "AS": return "NL"
        case "MX": return "MX"
        case "TO", "V": return "CA"
        case "AX": return "AU"
        case "SA": return "BR"
        default: return "??"
        }
    }
}
