import Foundation

class PerformanceStore: ObservableObject {
    static let shared = PerformanceStore()

    @Published var metrics: [String: PerformanceMetrics] = [:]

    private init() {}

    private var loadedIndex: String?

    // Loads performance for an index (nil = S&P 500). Clears old numbers first so
    // tiles never show another index's values, and ignores late replies.
    func reload(index: String?) async {
        let requested = index ?? "sp500"
        // Вместо пустого экрана — последний ответ с диска (или встроенный снимок S&P 500).
        let cached = DiskCache.load([String: PerformanceMetrics].self, key: "perf_" + requested)?.value
            ?? BundledSnapshot.load(index: requested)?.performance
        await MainActor.run {
            self.loadedIndex = requested
            self.metrics = cached ?? [:]
        }
        guard let fetched = try? await NetworkService.shared.fetchPerformance(index: index) else { return }
        await MainActor.run {
            if self.loadedIndex == requested { self.metrics = fetched }
        }
        DiskCache.save(fetched, key: "perf_" + requested)
    }

    /// Тихое обновление без сброса (крипта, раз в минуту): если индекс всё ещё на экране.
    func refreshQuietly(index: String?) async {
        let requested = index ?? "sp500"
        guard loadedIndex == requested,
              let fetched = try? await NetworkService.shared.fetchPerformance(index: index) else { return }
        await MainActor.run {
            if self.loadedIndex == requested { self.metrics = fetched }
        }
        DiskCache.save(fetched, key: "perf_" + requested)
    }

    // Resolves a ticker's % change for a given PeriodSwitchView period. "SC" has no
    // historical value here - callers should use the live WebSocket price for it.
    func changePercent(for ticker: String, period: String) -> Double? {
        guard period != "SC" else { return nil }
        return metrics[ticker]?.value(forPeriod: period)
    }
}
