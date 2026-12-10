import Testing
import Foundation
import CoreGraphics
@testable import SP500Heatmap

struct ReplayTests {
    // MARK: Интерполяция

    @Test func interpolatesBetweenFrames() {
        let v: [Double] = [0, 0, 10, -4, 20, -8]   // 3 кадра × 2 тикера
        let mid = ReplayMath.interpolate(values: v, tickerCount: 2, frameCount: 3, position: 0.5)
        #expect(mid == [5, -2])
        let second = ReplayMath.interpolate(values: v, tickerCount: 2, frameCount: 3, position: 1.75)
        #expect(abs(second[0] - 17.5) < 1e-9 && abs(second[1] + 7) < 1e-9)
    }

    @Test func interpolationClampsAndKeepsGaps() {
        let v: [Double] = [1, .nan, 3, 4]
        let start = ReplayMath.interpolate(values: v, tickerCount: 2, frameCount: 2, position: -5)
        #expect(start[0] == 1 && start[1].isNaN)
        let end = ReplayMath.interpolate(values: v, tickerCount: 2, frameCount: 2, position: 99)
        #expect(end == [3, 4])
        let half = ReplayMath.interpolate(values: v, tickerCount: 2, frameCount: 2, position: 0.5)
        #expect(half[0] == 2)
        #expect(half[1] == 4)             // пропуск в первом кадре — берём известное значение
        #expect(ReplayMath.blend(.nan, .nan, 0.5).isNaN)
    }

    // MARK: Шаг и периоды

    @Test func stepChoice() {
        #expect(ReplayMath.step(from: "2026-12-01", to: "2026-12-08") == "day")
        #expect(ReplayMath.step(from: "2025-12-10", to: "2026-12-10") == "day")
        #expect(ReplayMath.step(from: "2021-12-10", to: "2026-12-10") == "week")
        #expect(ReplayMath.step(from: "2020-02-19", to: "2020-08-18") == "day")
    }

    @Test func standardPeriods() {
        #expect(ReplayMath.period(.week, end: "2026-12-10")?.from == "2026-12-03")
        #expect(ReplayMath.period(.month, end: "2026-12-10")?.from == "2026-11-10")
        #expect(ReplayMath.period(.ytd, end: "2026-12-10")?.from == "2025-12-31")
        #expect(ReplayMath.period(.year, end: "2026-12-10")?.from == "2025-12-10")
        #expect(ReplayMath.period(.fiveYears, end: "2026-12-10")?.from == "2021-12-10")
        #expect(ReplayMath.period(.custom, end: "2026-12-10") == nil)
        #expect(ReplayMath.period(.week, end: "garbage") == nil)
    }

    @Test func colorCapGrowsWithSpan() {
        #expect(ReplayMath.colorCap(days: 7) < ReplayMath.colorCap(days: 30))
        #expect(ReplayMath.colorCap(days: 30) < ReplayMath.colorCap(days: 365))
        #expect(ReplayMath.colorCap(days: 365) < ReplayMath.colorCap(days: 1800))
    }

    // MARK: Разбор JSON

    private let json = """
    {"index":"sp500","dates":["2026-01-02","2026-01-05","2026-01-06"],"tickers":["AAPL","NVDA"],
     "frames":[[0.0,0.0],[1.2,null],[2.5,-3.0]],"sectors":{"AAPL":"Information Technology"},
     "events":[{"date":"2026-01-06","ticker":"NVDA","pct":-24.5,"kind":"earnings","title":null},
               {"date":"2026-01-05","ticker":"AAPL","pct":4.0,"kind":"news","title":"Launch event"}]}
    """

    @Test func decodesReplayResponse() throws {
        let d = try JSONDecoder().decode(ReplayData.self, from: Data(json.utf8))
        #expect(d.frameCount == 3)
        #expect(d.tickers == ["AAPL", "NVDA"])
        #expect(d.values.count == 6)
        #expect(d.values[2] == 1.2 && d.values[3].isNaN && d.values[5] == -3.0)
        #expect(d.sectors["AAPL"] == "Information Technology")
        #expect(d.events.count == 2 && d.events[0].title == nil && d.events[1].title == "Launch event")
        #expect(d.values(at: 0.5)[0] == 0.6)
    }

    @Test func rejectsMismatchedFrames() {
        let bad = """
        {"index":"sp500","dates":["2026-01-02","2026-01-05"],"tickers":["AAPL","NVDA"],"frames":[[0.0],[1.0]]}
        """
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ReplayData.self, from: Data(bad.utf8)) }
        let short = """
        {"index":"sp500","dates":["2026-01-02"],"tickers":["AAPL"],"frames":[[0.0]]}
        """
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ReplayData.self, from: Data(short.utf8)) }
    }

    @Test func decodesPresets() throws {
        let p = try JSONDecoder().decode([ReplayPreset].self, from: Data(#"[{"id":"covid2020","from":"2020-02-19","to":"2020-08-18"}]"#.utf8))
        #expect(p == [ReplayPreset(id: "covid2020", from: "2020-02-19", to: "2020-08-18")])
    }

    // MARK: Подписи

    @Test func frameLookup() {
        let d = ["2026-01-02", "2026-01-05", "2026-01-06"]
        #expect(ReplayMath.frameIndex(for: "2026-01-05", in: d) == 1)
        #expect(ReplayMath.frameIndex(for: "2026-01-03", in: d) == 1)   // выходной → следующий кадр
        #expect(ReplayMath.frameIndex(for: "2026-01-09", in: d) == nil)
    }

    @Test func selectsBiggestMovesWithoutOverlap() {
        let d = (0..<60).map { ReplayMath.format(Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 86_400)) }
        let events = [
            ReplayEvent(date: d[10], ticker: "A", pct: 30, kind: "earnings", title: nil),
            ReplayEvent(date: d[11], ticker: "B", pct: 25, kind: "move", title: nil),     // слишком близко к A
            ReplayEvent(date: d[40], ticker: "C", pct: -12, kind: "news", title: "x"),
            ReplayEvent(date: d[20], ticker: "D", pct: 1.5, kind: "move", title: nil),    // мелкое
        ]
        let picked = ReplayMath.selectCaptions(events: events, dates: d)
        #expect(picked.map(\.ticker) == ["A", "C"])
        #expect(picked[0].frame == 10)
        #expect(ReplayMath.selectCaptions(events: events, dates: d, tickers: ["C"]).map(\.ticker) == ["C"])
    }

    @Test func captionsFadeAndExpire() {
        let c = ReplayMath.Caption(frame: 10, ticker: "A", pct: 9, kind: "move", title: nil)
        #expect(ReplayMath.activeCaptions([c], at: 9.9, frameCount: 100).isEmpty)
        let early = ReplayMath.activeCaptions([c], at: 10.1, frameCount: 100)
        #expect(early.count == 1 && early[0].opacity < 0.5)
        let mid = ReplayMath.activeCaptions([c], at: 12, frameCount: 100)
        #expect(mid[0].opacity == 1)
        #expect(ReplayMath.activeCaptions([c], at: 10 + ReplayMath.holdFrames(frameCount: 100) + 1, frameCount: 100).isEmpty)
    }

    @Test func formatsSignedPercent() {
        let us = Locale(identifier: "en_US")
        #expect(ReplayMath.signedPercent(24.3, locale: us) == "+24%")
        #expect(ReplayMath.signedPercent(3.46, locale: us) == "+3.5%")
        #expect(ReplayMath.signedPercent(-3.46, locale: us).hasSuffix("3.5%"))
        #expect(ReplayMath.kindKey("earnings") == "Earnings")
        #expect(ReplayMath.kindKey("whatever") == "Big move")
    }

    @Test func cleansModelOutput() {
        #expect(ReplayReasoner.clean("  Regulator approves merger. ") == "Regulator approves merger")
        #expect(ReplayReasoner.clean("") == nil)
        #expect(ReplayReasoner.clean("a\nb") == nil)
        #expect(ReplayReasoner.clean(String(repeating: "x", count: 100)) == nil)
    }

    // MARK: Темп

    @Test func pacing() {
        #expect(abs(ReplayMath.secondsPerFrame(frameCount: 6) * 5 - 10) < 1e-9)       // неделя: 10 с
        #expect(abs(ReplayMath.secondsPerFrame(frameCount: 261) * 260 - 40) < 1e-9)   // 5 лет: 40 с
        #expect(ReplayMath.defaultVideoSeconds(frameCount: 5) == 10)
        #expect(ReplayMath.defaultVideoSeconds(frameCount: 80) == 20)
        #expect(ReplayMath.defaultVideoSeconds(frameCount: 500) == 30)
    }

    // MARK: Раскладка

    @Test func squarifyFillsRectangle() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
        let rects = ReplayLayout.squarify([50, 30, 10, 5, 5], in: rect)
        #expect(rects.count == 5)
        let area = rects.reduce(0) { $0 + $1.width * $1.height }
        #expect(abs(area - 120_000) < 1)
        #expect(rects.allSatisfy { $0.minX >= -0.01 && $0.minY >= -0.01 && $0.maxX <= 400.01 && $0.maxY <= 300.01 })
        #expect(rects[0].width * rects[0].height > rects[1].width * rects[1].height)
    }

    @Test func layoutGroupsTickersBySector() {
        let l = ReplayLayout.build(tickers: ["A", "B", "C", "D"],
                                   caps: ["A": 100, "B": 50, "C": 80],        // D без капитализации — остаётся на карте
                                   sectors: ["A": "Tech", "B": "Tech", "C": "Energy", "D": "Energy"],
                                   size: CGSize(width: 390, height: 600))
        #expect(l.tiles.count == 4 && l.sectors.count == 2)
        #expect(Set(l.tiles.map(\.dataIndex)) == [0, 1, 2, 3])
        #expect(l.tiles.allSatisfy { $0.rect.width > 0 && $0.rect.height > 0 })
        let a = l.tiles[l.tileByTicker["A"]!].rect, b = l.tiles[l.tileByTicker["B"]!].rect
        #expect(a.width * a.height > b.width * b.height)
    }
}
