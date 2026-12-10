import Foundation

// Market Replay: данные ответа GET /api/v1/replay и разбор JSON.

struct ReplayEvent: Decodable, Equatable {
    let date: String
    let ticker: String
    let pct: Double
    let kind: String
    let title: String?

    init(date: String, ticker: String, pct: Double, kind: String, title: String?) {
        self.date = date; self.ticker = ticker; self.pct = pct; self.kind = kind; self.title = title
    }
}

/// Кадры повтора: накопленный % от первой даты. Значения лежат одним плоским массивом
/// (кадр × тикер), пустые значения (null) хранятся как NaN.
struct ReplayData: Decodable {
    let index: String
    let dates: [String]
    let tickers: [String]
    let values: [Double]
    let sectors: [String: String]
    let events: [ReplayEvent]

    var frameCount: Int { dates.count }

    enum CodingKeys: String, CodingKey { case index, dates, tickers, frames, sectors, events }

    init(index: String, dates: [String], tickers: [String], values: [Double],
         sectors: [String: String], events: [ReplayEvent]) {
        self.index = index; self.dates = dates; self.tickers = tickers
        self.values = values; self.sectors = sectors; self.events = events
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let dates = try c.decode([String].self, forKey: .dates)
        let tickers = try c.decode([String].self, forKey: .tickers)
        index = try c.decode(String.self, forKey: .index)
        self.dates = dates
        self.tickers = tickers
        sectors = (try? c.decode([String: String].self, forKey: .sectors)) ?? [:]
        events = (try? c.decode([ReplayEvent].self, forKey: .events)) ?? []
        let frames = try c.decode([[Double?]].self, forKey: .frames)
        guard dates.count >= 2, frames.count == dates.count, !tickers.isEmpty,
              frames.allSatisfy({ $0.count == tickers.count }) else {
            throw DecodingError.dataCorruptedError(forKey: .frames, in: c,
                debugDescription: "frames do not match dates and tickers")
        }
        var flat = [Double]()
        flat.reserveCapacity(frames.count * tickers.count)
        for row in frames { for v in row { flat.append(v ?? .nan) } }
        values = flat
    }

    /// Значения всех тикеров в точке `position` (дробный индекс кадра) — линейная интерполяция между кадрами.
    func values(at position: Double) -> [Double] {
        ReplayMath.interpolate(values: values, tickerCount: tickers.count, frameCount: frameCount, position: position)
    }
}

struct ReplayPreset: Decodable, Equatable, Identifiable {
    let id: String
    let from: String
    let to: String
}

/// Выбранный период повтора.
struct ReplayPeriod: Equatable, Identifiable {
    enum Kind: Equatable { case week, month, ytd, year, fiveYears, custom, preset }
    let kind: Kind
    let presetId: String?
    let from: String
    let to: String

    var id: String { kind == .preset ? "preset:\(presetId ?? "")" : "\(kind):\(from):\(to)" }
}
