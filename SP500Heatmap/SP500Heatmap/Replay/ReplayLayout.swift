import Foundation
import CoreGraphics

/// Раскладка карты повтора: сектора по капитализации, внутри — компании (двухуровневый treemap).
/// Раскладка не меняется от кадра к кадру — считается один раз на размер.
struct ReplayLayout {
    struct Tile {
        let dataIndex: Int      // индекс тикера в ReplayData.tickers
        let ticker: String
        let rect: CGRect
    }
    struct SectorBox {
        let name: String
        let rect: CGRect
        let header: CGFloat     // высота полосы с названием сектора (0 — не рисуем)
    }

    var tiles: [Tile] = []
    var sectors: [SectorBox] = []
    var tileByTicker: [String: Int] = [:]   // тикер → позиция в `tiles`

    static func build(tickers: [String], caps: [String: Double], sectors: [String: String],
                      size: CGSize) -> ReplayLayout {
        var layout = ReplayLayout()
        guard size.width > 4, size.height > 4, !tickers.isEmpty else { return layout }
        // Тикеры без капитализации получают малый вес, чтобы остаться на карте.
        let known = tickers.compactMap { caps[$0] }.filter { $0 > 0 }
        let fallback = (known.min() ?? 1) * 0.5
        var groups: [String: [(Int, Double)]] = [:]
        for (i, t) in tickers.enumerated() {
            let cap = max(caps[t] ?? 0, 0)
            groups[sectors[t] ?? "Other", default: []].append((i, cap > 0 ? cap : fallback))
        }
        let ordered = groups.map { (name: $0.key, items: $0.value.sorted { $0.1 > $1.1 }) }
            .sorted { $0.items.reduce(0) { $0 + $1.1 } > $1.items.reduce(0) { $0 + $1.1 } }
        let sectorRects = squarify(ordered.map { $0.items.reduce(0) { $0 + $1.1 } },
                                   in: CGRect(origin: .zero, size: size))
        for (g, group) in ordered.enumerated() where g < sectorRects.count {
            let r = sectorRects[g]
            let header: CGFloat = (r.width >= 70 && r.height >= 56) ? 12 : 0
            layout.sectors.append(SectorBox(name: group.name, rect: r, header: header))
            let inner = CGRect(x: r.minX, y: r.minY + header, width: r.width, height: r.height - header)
            let rects = squarify(group.items.map { $0.1 }, in: inner)
            for (k, item) in group.items.enumerated() where k < rects.count {
                layout.tileByTicker[tickers[item.0]] = layout.tiles.count
                layout.tiles.append(Tile(dataIndex: item.0, ticker: tickers[item.0], rect: rects[k]))
            }
        }
        return layout
    }

    /// Squarified treemap: веса по убыванию → прямоугольники в том же порядке.
    static func squarify(_ weights: [Double], in rect: CGRect) -> [CGRect] {
        let total = weights.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }
        let scale = Double(rect.width * rect.height) / total
        let areas = weights.map { CGFloat(max($0, 0) * scale) }
        var result: [CGRect] = []
        var r = rect
        var i = 0

        func worst(_ sum: CGFloat, _ maxA: CGFloat, _ minA: CGFloat, _ side: CGFloat) -> CGFloat {
            guard sum > 0, minA > 0, side > 0 else { return .infinity }
            return max(side * side * maxA / (sum * sum), sum * sum / (side * side * minA))
        }

        while i < areas.count {
            let side = min(r.width, r.height)
            var end = i + 1
            var sum = areas[i], maxA = areas[i], minA = areas[i]
            var best = worst(sum, maxA, minA, side)
            while end < areas.count {
                let s2 = sum + areas[end]
                let w = worst(s2, max(maxA, areas[end]), min(minA, areas[end]), side)
                if w > best { break }
                best = w; sum = s2; maxA = max(maxA, areas[end]); minA = min(minA, areas[end]); end += 1
            }
            if r.width >= r.height {
                let w = sum > 0 ? min(sum / r.height, r.width) : 0
                var y = r.minY
                for k in i..<end {
                    let h = sum > 0 ? areas[k] / sum * r.height : 0
                    result.append(CGRect(x: r.minX, y: y, width: w, height: h)); y += h
                }
                r = CGRect(x: r.minX + w, y: r.minY, width: r.width - w, height: r.height)
            } else {
                let h = sum > 0 ? min(sum / r.width, r.height) : 0
                var x = r.minX
                for k in i..<end {
                    let w = sum > 0 ? areas[k] / sum * r.width : 0
                    result.append(CGRect(x: x, y: r.minY, width: w, height: h)); x += w
                }
                r = CGRect(x: r.minX, y: r.minY + h, width: r.width, height: r.height - h)
            }
            i = end
        }
        return result
    }
}
