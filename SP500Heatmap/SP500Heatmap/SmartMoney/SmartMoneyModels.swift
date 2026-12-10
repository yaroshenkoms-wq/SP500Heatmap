import Foundation

/// GET /api/v1/smartmoney?index=<id>&days=30|90 — сводка по одной компании.
struct SmartMoneyItem: Codable, Equatable {
    var insiderBuyUSD: Double = 0
    var insiderSellUSD: Double = 0
    var insiderBuyers: Int = 0
    var insiderSellers: Int = 0
    var congressBuys: Int = 0
    var congressSells: Int = 0
    var guruHolders: Int = 0
    var guruAdded: Int = 0
    var guruReduced: Int = 0
    /// −1 (продают) … +1 (покупают); nil — данных нет.
    var score: Double?

    enum CodingKeys: String, CodingKey {
        case insiderBuyUSD = "insider_buy_usd", insiderSellUSD = "insider_sell_usd"
        case insiderBuyers = "insider_buyers", insiderSellers = "insider_sellers"
        case congressBuys = "congress_buys", congressSells = "congress_sells"
        case guruHolders = "guru_holders", guruAdded = "guru_added", guruReduced = "guru_reduced"
        case score
    }

    init() {}

    // Терпимый разбор: любого поля может не быть, числа могут прийти как целые или дробные.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func dbl(_ k: CodingKeys) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? 0 }
        func int(_ k: CodingKeys) -> Int {
            if let v = try? c.decodeIfPresent(Int.self, forKey: k) { return v }
            return Int((try? c.decodeIfPresent(Double.self, forKey: k)) ?? 0)
        }
        insiderBuyUSD = dbl(.insiderBuyUSD)
        insiderSellUSD = dbl(.insiderSellUSD)
        insiderBuyers = int(.insiderBuyers)
        insiderSellers = int(.insiderSellers)
        congressBuys = int(.congressBuys)
        congressSells = int(.congressSells)
        guruHolders = int(.guruHolders)
        guruAdded = int(.guruAdded)
        guruReduced = int(.guruReduced)
        score = (try? c.decodeIfPresent(Double.self, forKey: .score)).flatMap { $0 }
    }

    /// Были ли покупки инсайдеров (значок на плитке).
    var hasInsiderBuys: Bool { insiderBuyers > 0 || insiderBuyUSD > 0 }
}

struct SmartMoneyResponse: Codable, Equatable {
    var asOf: String?
    var days: Int?
    var items: [String: SmartMoneyItem]

    enum CodingKeys: String, CodingKey { case asOf = "as_of", days, items }

    init(asOf: String? = nil, days: Int? = nil, items: [String: SmartMoneyItem]) {
        self.asOf = asOf; self.days = days; self.items = items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asOf = try? c.decodeIfPresent(String.self, forKey: .asOf)
        days = try? c.decodeIfPresent(Int.self, forKey: .days)
        items = (try? c.decode([String: SmartMoneyItem].self, forKey: .items)) ?? [:]
    }
}

/// Одна сделка из GET /api/v1/smartmoney/{ticker}.
struct SmartTransaction: Codable, Equatable, Identifiable {
    var date: String
    var who: String
    var role: String?
    var source: String      // insider | congress | guru
    var type: String        // buy | sell
    var shares: Double?
    var valueUSD: Double?
    var url: String?

    enum CodingKeys: String, CodingKey { case date, who, role, source, type, shares, valueUSD = "value_usd", url }

    var id: String { "\(date)|\(who)|\(source)|\(type)|\(shares ?? 0)|\(valueUSD ?? 0)" }
    var isBuy: Bool { type.lowercased() == "buy" }

    /// Ссылка только на https/http — первоисточник (SEC, Конгресс, 13F).
    var sourceURL: URL? {
        guard let url, let u = URL(string: url), let s = u.scheme?.lowercased(), s == "https" || s == "http" else { return nil }
        return u
    }

    init(date: String, who: String, role: String?, source: String, type: String, shares: Double?, valueUSD: Double?, url: String?) {
        self.date = date; self.who = who; self.role = role; self.source = source
        self.type = type; self.shares = shares; self.valueUSD = valueUSD; self.url = url
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        who = (try? c.decode(String.self, forKey: .who)) ?? ""
        role = try? c.decodeIfPresent(String.self, forKey: .role)
        source = (try? c.decode(String.self, forKey: .source)) ?? ""
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        shares = (try? c.decodeIfPresent(Double.self, forKey: .shares)).flatMap { $0 }
        valueUSD = (try? c.decodeIfPresent(Double.self, forKey: .valueUSD)).flatMap { $0 }
        url = try? c.decodeIfPresent(String.self, forKey: .url)
    }
}

struct SmartTransactionsResponse: Codable, Equatable {
    var ticker: String
    var transactions: [SmartTransaction]

    init(ticker: String, transactions: [SmartTransaction]) { self.ticker = ticker; self.transactions = transactions }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ticker = (try? c.decode(String.self, forKey: .ticker)) ?? ""
        transactions = (try? c.decode([SmartTransaction].self, forKey: .transactions)) ?? []
    }
}

extension NetworkService {
    func fetchSmartMoney(index: String, days: Int) async throws -> SmartMoneyResponse {
        guard var comps = URLComponents(string: "\(Config.baseURL)/api/v1/smartmoney") else { throw NetworkError.invalidURL }
        comps.queryItems = [URLQueryItem(name: "index", value: index), URLQueryItem(name: "days", value: String(days))]
        guard let url = comps.url else { throw NetworkError.invalidURL }
        let data = try await fetchData(url, timeout: 15)
        return try JSONDecoder().decode(SmartMoneyResponse.self, from: data)
    }

    func fetchSmartTransactions(ticker: String, days: Int) async throws -> SmartTransactionsResponse {
        let encoded = ticker.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ticker
        guard let url = URL(string: "\(Config.baseURL)/api/v1/smartmoney/\(encoded)?days=\(days)") else { throw NetworkError.invalidURL }
        let data = try await fetchData(url, timeout: 15)
        return try JSONDecoder().decode(SmartTransactionsResponse.self, from: data)
    }
}

#if DEBUG
/// Мок-данные для отладки, пока сервера нет. В релизной сборке этого кода нет.
enum SmartMoneyMock {
    private static func seed(_ s: String) -> Int { s.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff } }

    static func item(_ ticker: String, days: Int) -> SmartMoneyItem? {
        let h = seed(ticker + String(days))
        if h % 5 == 0 { return nil }                       // часть компаний без данных
        var it = SmartMoneyItem()
        let score = Double((h % 201) - 100) / 100
        it.score = score
        it.insiderBuyers = score > 0.2 ? 1 + h % 3 : 0
        it.insiderBuyUSD = it.insiderBuyers > 0 ? Double(50_000 + (h % 90) * 20_000) : 0
        it.insiderSellers = score < 0 ? 1 + h % 4 : 0
        it.insiderSellUSD = it.insiderSellers > 0 ? Double(100_000 + (h % 70) * 50_000) : 0
        it.congressBuys = h % 7 == 0 ? 1 : 0
        it.guruHolders = h % 4
        it.guruAdded = h % 3 == 0 ? 1 : 0
        return it
    }

    static func transactions(_ ticker: String, days: Int) -> [SmartTransaction] {
        let h = seed(ticker)
        let cal = Calendar(identifier: .gregorian)
        func day(_ ago: Int) -> String {
            let d = cal.date(byAdding: .day, value: -ago, to: Date()) ?? Date()
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
            return f.string(from: d)
        }
        let all: [(Int, SmartTransaction)] = [
            (4, SmartTransaction(date: day(4), who: "J. Example", role: "CEO", source: "insider", type: "buy",
                                 shares: Double(1_000 + h % 4_000), valueUSD: Double(180_000 + (h % 50) * 10_000), url: "https://www.sec.gov/cgi-bin/browse-edgar")),
            (11, SmartTransaction(date: day(11), who: "A. Sample", role: "Director", source: "insider", type: "sell",
                                  shares: 2_500, valueUSD: 410_000, url: "https://www.sec.gov/cgi-bin/browse-edgar")),
            (19, SmartTransaction(date: day(19), who: "Rep. Demo", role: "House", source: "congress", type: "buy",
                                  shares: nil, valueUSD: 32_500, url: "https://disclosures-clerk.house.gov/")),
            (60, SmartTransaction(date: day(60), who: "Sample Capital", role: "13F", source: "guru", type: "buy",
                                  shares: 120_000, valueUSD: 21_400_000, url: "https://www.sec.gov/edgar/search/")),
        ]
        return all.filter { $0.0 <= days }.map(\.1)
    }
}
#endif
