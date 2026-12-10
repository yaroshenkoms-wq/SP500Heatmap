import Foundation

/// Тип события; rawValue — то, что отдаёт GET /api/v1/events.
enum MarketEventKind: String, CaseIterable, Identifiable {
    case earnings, exDividend = "ex_dividend", dividendPay = "dividend_pay", high52, low52, insiderBuy = "insider_buy"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .earnings: return "doc.text"
        case .exDividend, .dividendPay: return "dollarsign.circle"
        case .high52: return "arrow.up.to.line"
        case .low52: return "arrow.down.to.line"
        case .insiderBuy: return "person.fill.badge.plus"
        }
    }

    var title: String {
        switch self {
        case .earnings: return AppLanguage.string("Earnings report", table: "Smart12")
        case .exDividend: return AppLanguage.string("Ex-dividend date", table: "Smart12")
        case .dividendPay: return AppLanguage.string("Dividend payment", table: "Smart12")
        case .high52: return AppLanguage.string("New 52-week high", table: "Smart12")
        case .low52: return AppLanguage.string("New 52-week low", table: "Smart12")
        case .insiderBuy: return AppLanguage.string("Insider purchase", table: "Smart12")
        }
    }
}

/// GET /api/v1/events?tickers=AAPL,MSFT&days=14
struct MarketEvent: Codable, Equatable, Identifiable {
    var ticker: String
    var date: String
    var kind: String
    var detail: String?

    var id: String { "\(ticker)|\(date)|\(kind)" }
    var eventKind: MarketEventKind? { MarketEventKind(rawValue: kind) }

    init(ticker: String, date: String, kind: String, detail: String? = nil) {
        self.ticker = ticker; self.date = date; self.kind = kind; self.detail = detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ticker = (try? c.decode(String.self, forKey: .ticker)) ?? ""
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
    }

    /// Дней до события от `today` (0 — сегодня); nil — дату не разобрать.
    func daysAway(from today: Date = Date(), calendar: Calendar = .current) -> Int? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        guard let d = f.date(from: String(date.prefix(10))) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: d)).day
    }
}

/// Какие события включил пользователь. Сервер получает по правилу на каждую бумагу из избранного и портфеля.
enum EventAlertPrefs {
    static let masterKey = "eventAlertsEnabled"
    /// Типы правил push на сервере.
    static let ruleKinds: [MarketEventKind] = [.earnings, .exDividend, .high52, .low52, .insiderBuy]
    static let maxTickers = 80

    static func key(_ kind: MarketEventKind) -> String { "eventAlert_" + kind.rawValue }

    static func isEnabled(_ kind: MarketEventKind, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key(kind))
    }

    /// Всё выключено одним переключателем.
    static func masterEnabled(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: masterKey) }

    static func enabledKinds(defaults: UserDefaults = .standard) -> [MarketEventKind] {
        guard masterEnabled(defaults: defaults) else { return [] }
        return ruleKinds.filter { isEnabled($0, defaults: defaults) }
    }

    /// Правила для сервера: тип × бумага. Бумаги без повторов, не больше `maxTickers`.
    static func rules(items: [(ticker: String, indexId: String)], defaults: UserDefaults = .standard) -> [[String: Any]] {
        let kinds = enabledKinds(defaults: defaults)
        guard !kinds.isEmpty else { return [] }
        var seen = Set<String>()
        var unique: [(ticker: String, indexId: String)] = []
        for item in items where seen.insert(item.ticker).inserted { unique.append(item) }
        var rules: [[String: Any]] = []
        for item in unique.prefix(maxTickers) {
            for kind in kinds {
                rules.append(["id": "ev-\(kind.rawValue)-\(item.ticker)", "type": kind.rawValue,
                              "ticker": item.ticker, "indexId": item.indexId])
            }
        }
        return rules
    }
}

extension NetworkService {
    func fetchEvents(tickers: [String], days: Int = 14) async throws -> [MarketEvent] {
        guard var comps = URLComponents(string: "\(Config.baseURL)/api/v1/events") else { throw NetworkError.invalidURL }
        comps.queryItems = [URLQueryItem(name: "tickers", value: tickers.joined(separator: ",")),
                            URLQueryItem(name: "days", value: String(days))]
        guard let url = comps.url else { throw NetworkError.invalidURL }
        let data = try await fetchData(url, timeout: 15)
        return try JSONDecoder().decode([MarketEvent].self, from: data)
    }
}
