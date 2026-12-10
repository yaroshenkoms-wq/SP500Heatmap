import Foundation
import SwiftUI

/// Сводка «Умные деньги» по индексу: одна загрузка на индекс и период (30 или 90 дней), затем из памяти и с диска.
@MainActor
final class SmartMoneyStore: ObservableObject {
    static let shared = SmartMoneyStore()
    static let daysKey = "smartMoneyDays"
    static let dayOptions = [30, 90]
    /// Индексы США: только по ним есть сделки инсайдеров, конгрессменов и 13F.
    static let supportedIndices: Set<String> = ["sp500", "nasdaq100", "dow30", "sp400", "sp600"]

    enum LoadState: Equatable { case idle, loading, failed }

    @Published var days: Int {
        didSet {
            guard Self.dayOptions.contains(days) else { days = 30; return }
            UserDefaults.standard.set(days, forKey: Self.daysKey)
        }
    }
    @Published private(set) var responses: [String: SmartMoneyResponse] = [:]
    @Published private(set) var states: [String: LoadState] = [:]
    private var fetched: Set<String> = []
    private var mocked: Set<String> = []

    /// Подменяется в тестах.
    var fetcher: (String, Int) async throws -> SmartMoneyResponse = { index, days in
        try await NetworkService.shared.fetchSmartMoney(index: index, days: days)
    }

    init() {
        let saved = UserDefaults.standard.integer(forKey: Self.daysKey)
        days = Self.dayOptions.contains(saved) ? saved : 30
    }

    static func key(index: String, days: Int) -> String { "\(index)|\(days)" }

    func state(index: String) -> LoadState { states[Self.key(index: index, days: days)] ?? .idle }

    func asOf(index: String) -> String? { responses[Self.key(index: index, days: days)]?.asOf }

    func item(ticker: String, index: String) -> SmartMoneyItem? {
        let k = Self.key(index: index, days: days)
        #if DEBUG
        if mocked.contains(k) { return SmartMoneyMock.item(ticker, days: days) }
        #endif
        return responses[k]?.items[ticker]
    }

    func score(ticker: String, index: String) -> Double? { item(ticker: ticker, index: index)?.score }

    /// Загружает сводку для текущего периода. `force` — нажали «Повторить».
    func load(index: String, force: Bool = false) async {
        let k = Self.key(index: index, days: days)
        let daysNow = days
        if !force, fetched.contains(k) { return }
        guard states[k] != .loading else { return }
        if responses[k] == nil, let cached = DiskCache.load(SmartMoneyResponse.self, key: "smart_" + k) {
            responses[k] = cached.value
        }
        states[k] = .loading
        do {
            let r = try await fetcher(index, daysNow)
            responses[k] = r
            mocked.remove(k)
            fetched.insert(k)
            states[k] = .idle
            DiskCache.save(r, key: "smart_" + k)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                states[k] = .idle
                return
            }
            #if DEBUG
            if responses[k] == nil {
                mocked.insert(k)
                fetched.insert(k)
                states[k] = .idle
                return
            }
            #endif
            // Есть старые данные с диска — показываем их; нет — ошибка и «Повторить».
            states[k] = responses[k] == nil ? .failed : .idle
        }
    }
}

extension ColorMetric {
    /// Цвет и подпись режима «Умные деньги»: шкала −1…+1.
    static func smartScoreLabel(_ score: Double) -> String {
        let text = formatDecimal(abs(score) < 0.005 ? 0 : score, fractionDigits: 2)
        return score > 0.004 ? "+" + text : text
    }
}
