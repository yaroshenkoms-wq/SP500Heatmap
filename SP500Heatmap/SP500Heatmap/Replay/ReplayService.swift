import Foundation

// Запросы Market Replay. Контракт сервера:
//   GET /api/v1/replay?index=&from=&to=&step=day|week
//   GET /api/v1/replay/presets
extension NetworkService {
    func fetchReplay(index: String, from: String, to: String, step: String) async throws -> ReplayData {
        guard var c = URLComponents(string: "\(Config.baseURL)/api/v1/replay") else { throw NetworkError.invalidURL }
        c.queryItems = [URLQueryItem(name: "index", value: index), URLQueryItem(name: "from", value: from),
                        URLQueryItem(name: "to", value: to), URLQueryItem(name: "step", value: step)]
        guard let url = c.url else { throw NetworkError.invalidURL }
        let data = try await fetchData(url, timeout: 40)
        do { return try JSONDecoder().decode(ReplayData.self, from: data) }
        catch { throw NetworkError.decodingError }
    }

    func fetchReplayPresets() async throws -> [ReplayPreset] {
        guard let url = URL(string: "\(Config.baseURL)/api/v1/replay/presets") else { throw NetworkError.invalidURL }
        let data = try await fetchData(url, timeout: 10)
        return try JSONDecoder().decode([ReplayPreset].self, from: data)
    }
}

/// Состав карты повтора: капитализация и сектор каждого тикера (из иерархии индекса).
struct ReplayUniverse {
    var caps: [String: Double] = [:]
    var sectors: [String: String] = [:]

    init(sectors list: [Sector]) {
        for s in list {
            for sub in s.subsectors {
                for c in sub.companies {
                    caps[c.ticker] = c.marketCap
                    sectors[c.ticker] = s.name
                }
            }
        }
    }
    init() {}
}

enum ReplayPresets {
    /// Запасной список, если сервер не отдал пресеты. Названия нейтральные.
    static let fallback: [ReplayPreset] = [
        ReplayPreset(id: "covid2020", from: "2020-02-19", to: "2020-08-18"),
        ReplayPreset(id: "rates2022", from: "2022-01-03", to: "2022-10-14"),
        ReplayPreset(id: "ai2023", from: "2023-01-03", to: "2023-07-31"),
    ]

    static func titleKey(_ id: String) -> String? {
        switch id {
        case "covid2020": return "COVID-19 market shock, 2020"
        case "rates2022": return "Interest-rate cycle, 2022"
        case "ai2023": return "AI-led rally, 2023"
        default: return nil
        }
    }
}

#if DEBUG
/// Данные для разработки, пока сервера нет: случайное блуждание по тикерам иерархии (только DEBUG).
enum ReplayMock {
    private struct RNG {
        var s: UInt64
        mutating func next() -> Double {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
        mutating func gauss() -> Double {
            let u = max(next(), 1e-9), v = next()
            return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
        }
    }

    static func data(index: String, from: String, to: String, step: String, universe: ReplayUniverse) -> ReplayData {
        var rng = RNG(s: UInt64(abs(from.hashValue &+ to.hashValue)) | 1)
        var dates: [String] = []
        if var d = ReplayMath.parse(from), let end = ReplayMath.parse(to) {
            let stride = step == "week" ? 7 : 1
            while d <= end {
                let wd = ReplayMath.utc.component(.weekday, from: d)
                if stride == 7 || (wd != 1 && wd != 7) { dates.append(ReplayMath.format(d)) }
                d = ReplayMath.utc.date(byAdding: .day, value: stride, to: d)!
            }
        }
        if dates.count < 2 { dates = [from, to] }
        let tickers = universe.caps.keys.sorted()
        let sectorNames = Set(universe.sectors.values).sorted()
        let n = dates.count
        let volScale = step == "week" ? 2.4 : 1.0
        var sectorDrift = [String: Double](); for s in sectorNames { sectorDrift[s] = rng.gauss() * 0.04 }
        var level = [Double](repeating: 0, count: tickers.count)   // накопленный %
        var frames: [[Double?]] = [[Double?](repeating: 0.0, count: tickers.count)]
        var events: [ReplayEvent] = []
        let kinds = ["earnings", "news", "dividend", "move"]
        let headlines = ["Regulator approves merger plan", "Company raises annual outlook",
                         "Supply disruption reported at key plant", "New product line announced"]
        for f in 1..<n {
            let market = rng.gauss() * 0.7 * volScale
            for (i, t) in tickers.enumerated() {
                var r = market + (sectorDrift[universe.sectors[t] ?? ""] ?? 0) + rng.gauss() * 1.3 * volScale
                if rng.next() < 0.0025 {
                    let jump = (rng.next() < 0.5 ? -1 : 1) * (6 + rng.next() * 18)
                    r += jump
                    let k = Int(rng.next() * 4) % 4
                    events.append(ReplayEvent(date: dates[f], ticker: t, pct: jump, kind: kinds[k],
                                              title: kinds[k] == "news" ? headlines[Int(rng.next() * 4) % 4] : nil))
                }
                level[i] = (1 + level[i] / 100) * (1 + r / 100) * 100 - 100
            }
            frames.append(level.map { Optional($0) })
        }
        let flat = frames.flatMap { $0.map { $0 ?? .nan } }
        return ReplayData(index: index, dates: dates, tickers: tickers, values: flat,
                          sectors: universe.sectors, events: events)
    }

    /// Мини-иерархия для `-openScreen replay`, когда сервер недоступен.
    static var universe: ReplayUniverse {
        var u = ReplayUniverse()
        let sectors: [(String, [(String, Double)])] = [
            ("Information Technology", [("AAPL", 3000), ("MSFT", 2900), ("NVDA", 2500), ("AVGO", 700), ("ORCL", 400), ("AMD", 250), ("ADBE", 220), ("CRM", 210), ("CSCO", 200), ("INTC", 120)]),
            ("Communication Services", [("GOOGL", 1900), ("META", 1300), ("NFLX", 350), ("DIS", 180), ("T", 140), ("VZ", 170)]),
            ("Consumer Discretionary", [("AMZN", 1800), ("TSLA", 800), ("HD", 370), ("MCD", 210), ("NKE", 120), ("SBUX", 100)]),
            ("Financials", [("BRK-B", 900), ("JPM", 560), ("V", 520), ("MA", 420), ("BAC", 300), ("GS", 150)]),
            ("Health Care", [("LLY", 700), ("UNH", 480), ("JNJ", 380), ("ABBV", 320), ("MRK", 260), ("PFE", 160)]),
            ("Energy", [("XOM", 480), ("CVX", 280), ("COP", 130)]),
            ("Industrials", [("GE", 200), ("CAT", 180), ("RTX", 150), ("UNP", 140)]),
            ("Consumer Staples", [("WMT", 600), ("PG", 380), ("KO", 270), ("PEP", 230)]),
            ("Utilities", [("NEE", 150), ("DUK", 85)]),
            ("Materials", [("LIN", 220), ("SHW", 80)]),
            ("Real Estate", [("PLD", 100), ("AMT", 95)]),
        ]
        for (s, items) in sectors { for (t, c) in items { u.caps[t] = c * 1e9; u.sectors[t] = s } }
        return u
    }
}
#endif
