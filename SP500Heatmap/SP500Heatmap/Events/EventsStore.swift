import Foundation
import SwiftUI

/// Ближайшие события по бумагам из избранного.
@MainActor
final class EventsStore: ObservableObject {
    enum State: Equatable { case idle, loading, failed }

    @Published private(set) var events: [MarketEvent] = []
    @Published private(set) var state: State = .idle
    private var loadedKey = ""

    var fetcher: ([String], Int) async throws -> [MarketEvent] = { tickers, days in
        try await NetworkService.shared.fetchEvents(tickers: tickers, days: days)
    }

    static func cacheKey(_ tickers: [String]) -> String { "events_" + tickers.sorted().joined(separator: "-").prefix(120) }

    func load(tickers: [String], force: Bool = false) async {
        let list = Array(tickers.prefix(EventAlertPrefs.maxTickers))
        guard !list.isEmpty else { events = []; state = .idle; return }
        let key = Self.cacheKey(list)
        if !force, key == loadedKey, state == .idle { return }
        if key != loadedKey, let cached = DiskCache.load([MarketEvent].self, key: key) {
            events = Self.upcoming(cached.value)
        } else if key != loadedKey {
            events = []
        }
        state = .loading
        do {
            let fetched = try await fetcher(list, 14)
            events = Self.upcoming(fetched)
            loadedKey = key
            state = .idle
            DiskCache.save(fetched, key: key)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { state = .idle; return }
            #if DEBUG
            events = Self.upcoming(Self.mock(list))
            loadedKey = key
            state = .idle
            #else
            state = events.isEmpty ? .failed : .idle
            #endif
        }
    }

    /// Только сегодняшние и будущие, по дате.
    nonisolated static func upcoming(_ list: [MarketEvent], today: Date = Date()) -> [MarketEvent] {
        list.filter { ($0.daysAway(from: today) ?? 0) >= 0 }
            .sorted { ($0.date, $0.ticker) < ($1.date, $1.ticker) }
    }

    #if DEBUG
    private static func mock(_ tickers: [String]) -> [MarketEvent] {
        let kinds: [MarketEventKind] = [.earnings, .exDividend, .high52, .insiderBuy, .dividendPay]
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return tickers.prefix(6).enumerated().map { i, t in
            let d = Calendar.current.date(byAdding: .day, value: 1 + i * 2, to: Date()) ?? Date()
            return MarketEvent(ticker: t, date: f.string(from: d), kind: kinds[i % kinds.count].rawValue,
                               detail: i % 2 == 0 ? "After close" : nil)
        }
    }
    #endif
}
