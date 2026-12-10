import Foundation
import CoreGraphics

/// Чистая логика повтора: интерполяция, шаг, периоды, подписи. Без UI — покрыта юнит-тестами.
enum ReplayMath {
    // MARK: Интерполяция

    static func blend(_ a: Double, _ b: Double, _ t: Double) -> Double {
        if a.isNaN { return b.isNaN ? .nan : b }
        if b.isNaN { return a }
        return a + (b - a) * t
    }

    static func interpolate(values: [Double], tickerCount: Int, frameCount: Int, position: Double) -> [Double] {
        guard tickerCount > 0, frameCount > 0, values.count >= tickerCount * frameCount else { return [] }
        let p = min(max(position, 0), Double(frameCount - 1))
        let i = min(Int(p.rounded(.down)), frameCount - 1)
        let j = min(i + 1, frameCount - 1)
        let t = p - Double(i)
        var out = [Double](repeating: .nan, count: tickerCount)
        let a = i * tickerCount, b = j * tickerCount
        for k in 0..<tickerCount {
            out[k] = (i == j || t == 0) ? values[a + k] : blend(values[a + k], values[b + k], t)
        }
        return out
    }

    // MARK: Шаг и периоды

    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    static func parse(_ iso: String) -> Date? { formatter().date(from: iso) }
    static func format(_ date: Date) -> String { formatter().string(from: date) }

    static func days(from: String, to: String) -> Int {
        guard let a = parse(from), let b = parse(to) else { return 0 }
        return max(0, utc.dateComponents([.day], from: a, to: b).day ?? 0)
    }

    /// Шаг кадров: до ~13 месяцев — дни, дальше — недели (≈ 260 кадров на 5 лет вместо 1 300).
    static func step(from: String, to: String) -> String {
        days(from: from, to: to) <= 400 ? "day" : "week"
    }

    /// Период «последняя неделя / месяц / с начала года / год / 5 лет» к дате `end`.
    static func period(_ kind: ReplayPeriod.Kind, end endISO: String) -> ReplayPeriod? {
        guard let end = parse(endISO) else { return nil }
        let start: Date?
        switch kind {
        case .week: start = utc.date(byAdding: .day, value: -7, to: end)
        case .month: start = utc.date(byAdding: .month, value: -1, to: end)
        case .ytd:
            var c = utc.dateComponents([.year], from: end); c.month = 1; c.day = 1
            // 31 декабря прошлого года — база для накопленного % с первого торгового дня.
            start = utc.date(from: c).flatMap { utc.date(byAdding: .day, value: -1, to: $0) }
        case .year: start = utc.date(byAdding: .year, value: -1, to: end)
        case .fiveYears: start = utc.date(byAdding: .year, value: -5, to: end)
        default: start = nil
        }
        guard let start else { return nil }
        return ReplayPeriod(kind: kind, presetId: nil, from: format(start), to: endISO)
    }

    /// Насыщенность цвета для накопленного % за период (как у периодов основной карты).
    static func colorCap(days: Int) -> Double {
        let key: String
        switch days {
        case ..<4: key = "1d"
        case ..<11: key = "7d"
        case ..<46: key = "30d"
        case ..<201: key = "180d"
        case ..<401: key = "1y"
        case ..<1201: key = "3y"
        default: key = "5y"
        }
        return SharedHeat.cap(forPeriod: key)
    }

    // MARK: Подписи на крупных движениях

    struct Caption: Identifiable, Equatable {
        let frame: Int
        let ticker: String
        let pct: Double
        let kind: String
        let title: String?
        var id: String { "\(frame)-\(ticker)-\(kind)" }
    }

    /// Первый кадр, чья дата не раньше даты события (даты — ISO, сравниваются как строки).
    static func frameIndex(for date: String, in dates: [String]) -> Int? {
        var lo = 0, hi = dates.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if dates[mid] < date { lo = mid + 1 } else { hi = mid }
        }
        return lo < dates.count ? lo : nil
    }

    /// Самые крупные движения без наложений: по убыванию |%|, не чаще одного на `minGap` кадров.
    static func selectCaptions(events: [ReplayEvent], dates: [String], tickers: Set<String>? = nil,
                               minAbsPct: Double = 3, maxCount: Int? = nil, minGap: Int? = nil) -> [Caption] {
        let n = dates.count
        guard n > 1 else { return [] }
        let limit = maxCount ?? max(3, min(14, n / 6))
        let gap = minGap ?? max(1, n / 20)
        let candidates = events
            .filter { abs($0.pct) >= minAbsPct && (tickers?.contains($0.ticker) ?? true) }
            .compactMap { e -> Caption? in
                guard let f = frameIndex(for: e.date, in: dates) else { return nil }
                return Caption(frame: f, ticker: e.ticker, pct: e.pct, kind: e.kind, title: e.title)
            }
            .sorted { abs($0.pct) > abs($1.pct) }
        var picked: [Caption] = []
        for c in candidates {
            if picked.count >= limit { break }
            if picked.contains(where: { abs($0.frame - c.frame) < gap }) { continue }
            picked.append(c)
        }
        return picked.sorted { $0.frame < $1.frame }
    }

    /// Сколько кадров подпись остаётся на экране.
    static func holdFrames(frameCount: Int) -> Double { max(2.0, Double(frameCount) / 18) }

    /// Подписи, видимые в точке `position`, с прозрачностью (плавное появление и затухание); не больше двух.
    static func activeCaptions(_ captions: [Caption], at position: Double, frameCount: Int) -> [(caption: Caption, opacity: Double)] {
        let hold = holdFrames(frameCount: frameCount)
        var out: [(Caption, Double)] = []
        for c in captions {
            let start = Double(c.frame)
            guard position >= start, position < start + hold else { continue }
            let fadeIn = min(1, (position - start) / 0.5)
            let fadeOut = min(1, (start + hold - position) / 0.7)
            out.append((c, max(0, min(fadeIn, fadeOut))))
        }
        return Array(out.suffix(2)).map { (caption: $0.0, opacity: $0.1) }
    }

    // MARK: Темп

    /// Секунд на один кадр при скорости 1×: весь повтор идёт 10–40 с.
    static func secondsPerFrame(frameCount: Int) -> Double {
        let total = min(40, max(10, Double(frameCount - 1) * 0.2))
        return total / Double(max(1, frameCount - 1))
    }

    /// Длительность ролика по умолчанию (секунды): 10–30 с.
    static func defaultVideoSeconds(frameCount: Int) -> Int {
        let s = Int((Double(frameCount) * 0.25).rounded())
        return min(30, max(10, s))
    }

    // MARK: Подписи

    static func kindKey(_ kind: String) -> String {
        switch kind {
        case "earnings": return "Earnings"
        case "news": return "News"
        case "dividend": return "Dividend"
        default: return "Big move"
        }
    }

    private static var percentFormatters: [String: NumberFormatter] = [:]
    private static let formatterLock = NSLock()
    /// «+24 %», «−3,5 %»: целое для больших значений, один знак после запятой для малых; язык приложения.
    static func signedPercent(_ value: Double, locale: Locale) -> String {
        formatterLock.lock(); defer { formatterLock.unlock() }
        let id = locale.identifier
        let f: NumberFormatter
        if let cached = percentFormatters[id] { f = cached } else {
            f = NumberFormatter()
            f.numberStyle = .percent
            f.locale = locale
            f.positivePrefix = "+" + (f.positivePrefix ?? "")
            percentFormatters[id] = f
        }
        f.maximumFractionDigits = abs(value) >= 10 ? 0 : 1
        f.minimumFractionDigits = f.maximumFractionDigits
        return f.string(from: NSNumber(value: value / 100)) ?? String(format: "%+.1f%%", value)
    }
}
