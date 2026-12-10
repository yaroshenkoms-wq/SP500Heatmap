import Foundation
import SwiftUI

/// Состояние проигрывателя: загрузка периода, позиция, пауза, скорость, подписи.
@MainActor
final class ReplayModel: ObservableObject {
    enum Phase { case loading, failed, ready }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var data: ReplayData?
    @Published private(set) var period: ReplayPeriod?
    @Published private(set) var captions: [ReplayMath.Caption] = []
    @Published private(set) var reasons: [String: String] = [:]   // caption.id → короткая причина (ИИ)
    @Published private(set) var presets: [ReplayPreset] = ReplayPresets.fallback
    @Published var position: Double = 0
    @Published private(set) var isPlaying = false
    @Published var speed: Double = 1

    private(set) var indexId = "sp500"
    private(set) var universe = ReplayUniverse()
    private(set) var endDate = ReplayMath.format(Date())
    private var capsByIndex: [Double] = []
    private var loadTask: Task<Void, Never>?
    private var playTask: Task<Void, Never>?
    private var reasonTask: Task<Void, Never>?
    private var configured = false

    static let speeds: [Double] = [0.5, 1, 2, 4]

    func configure(indexId: String, universe: ReplayUniverse, historyThrough: String?) {
        guard !configured else { return }
        configured = true
        self.indexId = indexId
        self.universe = universe
        if let h = historyThrough, ReplayMath.parse(h) != nil { endDate = h }
        if let p = ReplayMath.period(.month, end: endDate) { select(p) }
        Task { await loadPresets() }
    }

    private func loadPresets() async {
        if let list = try? await NetworkService.shared.fetchReplayPresets(), !list.isEmpty { presets = list }
    }

    var frameCount: Int { data?.frameCount ?? 0 }
    var maxPosition: Double { Double(max(0, frameCount - 1)) }
    var atEnd: Bool { frameCount > 0 && position >= maxPosition - 0.0001 }

    func select(_ p: ReplayPeriod) {
        period = p
        load()
    }

    func load() {
        guard let period else { return }
        pause()
        loadTask?.cancel(); reasonTask?.cancel()
        phase = .loading
        let index = indexId, universe = universe
        loadTask = Task { [weak self] in
            let step = ReplayMath.step(from: period.from, to: period.to)
            do {
                let d: ReplayData
                do {
                    d = try await NetworkService.shared.fetchReplay(index: index, from: period.from, to: period.to, step: step)
                } catch {
                    #if DEBUG
                    if UserDefaults.standard.bool(forKey: "replayNoMock") { throw error }
                    let u = universe.caps.isEmpty ? ReplayMock.universe : universe
                    self?.universe = u
                    d = ReplayMock.data(index: index, from: period.from, to: period.to, step: step, universe: u)
                    #else
                    throw error
                    #endif
                }
                guard !Task.isCancelled, let self else { return }
                self.apply(d)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.phase = .failed
            }
        }
    }

    private func apply(_ d: ReplayData) {
        data = d
        capsByIndex = d.tickers.map { universe.caps[$0] ?? 0 }
        captions = ReplayMath.selectCaptions(events: d.events, dates: d.dates)
        reasons = [:]
        position = 0
        phase = .ready
        startReasons()
        // Небольшая пауза на первом кадре, затем воспроизведение.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.phase == .ready, !self.isPlaying, self.position == 0 else { return }
            self.play()
        }
    }

    private func startReasons() {
        let code = AppLanguage.effectiveCode
        guard ReplayReasoner.isAvailable(languageCode: code) else { return }
        let items = captions.filter { $0.kind == "news" && ($0.title ?? "").isEmpty == false }
        reasonTask = Task { [weak self] in
            for c in items {
                guard !Task.isCancelled else { return }
                if let r = await ReplayReasoner.rephrase(title: c.title ?? "", ticker: c.ticker, languageCode: code) {
                    self?.reasons[c.id] = r
                }
            }
        }
    }

    // MARK: Воспроизведение

    func play() {
        guard let data, phase == .ready else { return }
        if atEnd { position = 0 }
        guard !isPlaying else { return }
        isPlaying = true
        let spf = ReplayMath.secondsPerFrame(frameCount: data.frameCount)
        playTask = Task { [weak self] in
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, self.isPlaying else { return }
                let now = clock.now
                let dt = Double((now - last).components.seconds) + Double((now - last).components.attoseconds) / 1e18
                last = now
                self.position = min(self.maxPosition, self.position + dt * self.speed / spf)
                if self.atEnd { self.isPlaying = false; return }
            }
        }
    }

    func pause() {
        isPlaying = false
        playTask?.cancel()
        playTask = nil
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func scrub(to value: Double) { position = min(max(value, 0), maxPosition) }

    func stop() {
        pause(); loadTask?.cancel(); reasonTask?.cancel()
    }

    // MARK: Производные значения

    func currentValues() -> [Double] { data?.values(at: position) ?? [] }

    /// Средневзвешенный по капитализации накопленный % индекса.
    func average(of values: [Double]) -> Double? {
        var sum = 0.0, weight = 0.0
        for (i, v) in values.enumerated() where !v.isNaN && i < capsByIndex.count {
            let w = max(capsByIndex[i], 0); sum += v * w; weight += w
        }
        if weight > 0 { return sum / weight }
        let finite = values.filter { !$0.isNaN }
        return finite.isEmpty ? nil : finite.reduce(0, +) / Double(finite.count)
    }

    func dateText(at position: Double) -> String {
        guard let data, !data.dates.isEmpty else { return "" }
        let i = min(max(Int(position.rounded()), 0), data.dates.count - 1)
        return localizedShortDate(data.dates[i]) ?? data.dates[i]
    }

    var colorCap: Double {
        guard let period else { return SharedHeat.cap }
        return ReplayMath.colorCap(days: ReplayMath.days(from: period.from, to: period.to))
    }

    func periodTitle(_ p: ReplayPeriod) -> String { ReplayModel.title(for: p) }

    static func title(for p: ReplayPeriod) -> String {
        func t(_ k: String) -> String { AppLanguage.string(k, table: "Replay") }
        switch p.kind {
        case .week: return t("Last week")
        case .month: return t("Last month")
        case .ytd: return t("Year to date")
        case .year: return t("Last year")
        case .fiveYears: return t("5 years")
        case .custom: return rangeText(p)
        case .preset:
            if let id = p.presetId, let k = ReplayPresets.titleKey(id) { return t(k) }
            return rangeText(p)
        }
    }

    static func rangeText(_ p: ReplayPeriod) -> String {
        let a = localizedShortDate(p.from) ?? p.from, b = localizedShortDate(p.to) ?? p.to
        return "\(a) – \(b)"
    }

    func captionLines(at position: Double) -> [ReplayCaptionLine] {
        guard let data else { return [] }
        return Self.lines(captions: captions, reasons: reasons, position: position, frameCount: data.frameCount)
    }

    /// Текст подписи: «NVDA +24 % · Earnings». Причина: ответ ИИ → заголовок новости → тип события.
    static func lines(captions: [ReplayMath.Caption], reasons: [String: String], position: Double,
                      frameCount: Int) -> [ReplayCaptionLine] {
        ReplayMath.activeCaptions(captions, at: position, frameCount: frameCount).map { item in
            let c = item.caption
            let reason: String
            if c.kind == "news", let title = c.title, !title.isEmpty { reason = reasons[c.id] ?? title }
            else { reason = AppLanguage.string(ReplayMath.kindKey(c.kind), table: "Replay") }
            let text = "\(c.ticker) \(ReplayMath.signedPercent(c.pct, locale: AppLanguage.locale)) · \(reason)"
            return ReplayCaptionLine(id: c.id, ticker: c.ticker, text: text, positive: c.pct >= 0, opacity: item.opacity)
        }
    }
}

struct ReplayCaptionLine: Identifiable, Equatable {
    let id: String
    let ticker: String
    let text: String
    let positive: Bool
    let opacity: Double
}
