import SwiftUI

/// Рисует карту повтора одним Canvas: плитки по раскладке, цвет по накопленному %.
/// Тот же код рисует и экран проигрывателя, и кадры экспортируемого видео.
struct ReplayMapCanvas: View {
    let layout: ReplayLayout
    let values: [Double]          // по индексу тикера в данных
    let cap: Double
    var highlight: Set<String> = []
    var palette: ColorPalette = .current

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.bg))
            for tile in layout.tiles {
                let v = tile.dataIndex < values.count ? values[tile.dataIndex] : .nan
                let rect = tile.rect.insetBy(dx: 0.5, dy: 0.5)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                let color = SharedHeat.color(for: v.isNaN ? nil : v, palette: palette, cap: cap)
                ctx.fill(Path(roundedRect: rect, cornerRadius: min(3, rect.width / 4)), with: .color(color))
                Self.label(&ctx, tile: tile, rect: rect, value: v)
            }
            for box in layout.sectors where box.header > 0 {
                let r = CGRect(x: box.rect.minX, y: box.rect.minY, width: box.rect.width, height: box.header)
                ctx.fill(Path(r), with: .color(Theme.bg2))
                let name = localizedSectorName(box.name).uppercased()
                let text = Text(verbatim: name).font(.system(size: 8, weight: .semibold)).foregroundColor(Theme.muted)
                var clipped = ctx
                clipped.clip(to: Path(r))
                clipped.draw(clipped.resolve(text), at: CGPoint(x: r.minX + 3, y: r.midY), anchor: .leading)
            }
            for t in highlight {
                guard let i = layout.tileByTicker[t] else { continue }
                let r = layout.tiles[i].rect.insetBy(dx: 1, dy: 1)
                ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(Theme.gold2), lineWidth: 2.5)
            }
        }
    }

    private static func label(_ ctx: inout GraphicsContext, tile: ReplayLayout.Tile, rect: CGRect, value: Double) {
        let side = min(rect.width, rect.height * 1.6)
        let fs = min(max(side * 0.24, 7), 26)
        let needW = fs * 0.62 * CGFloat(tile.ticker.count)
        guard rect.height >= fs * 1.5, rect.width >= needW + 4 else { return }
        let showPct = !value.isNaN && rect.height >= fs * 2.7 && rect.width >= fs * 3.6
        let center = CGPoint(x: rect.midX, y: rect.midY - (showPct ? fs * 0.5 : 0))
        let t = Text(verbatim: tile.ticker).font(.system(size: fs, weight: .semibold)).foregroundColor(HeatmapColor.tileText)
        ctx.draw(ctx.resolve(t), at: center, anchor: .center)
        if showPct {
            let p = Text(verbatim: ReplayMath.signedPercent(value, locale: AppLanguage.locale))
                .font(.system(size: fs * 0.72, weight: .regular)).foregroundColor(HeatmapColor.tileText.opacity(0.85))
            ctx.draw(ctx.resolve(p), at: CGPoint(x: rect.midX, y: rect.midY + fs * 0.62), anchor: .center)
        }
    }
}

/// Хранит раскладку для последнего размера, чтобы не пересчитывать её каждый кадр.
final class ReplayLayoutCache {
    private var size: CGSize = .zero
    private var key = ""
    private var layout = ReplayLayout()

    func layout(for size: CGSize, key: String, tickers: [String], universe: ReplayUniverse, data: ReplayData) -> ReplayLayout {
        if size == self.size && key == self.key { return layout }
        layout = ReplayLayout.build(tickers: tickers, caps: universe.caps,
                                    sectors: universe.sectors.merging(data.sectors) { mine, _ in mine }, size: size)
        self.size = size; self.key = key
        return layout
    }
}

/// Карта проигрывателя: подгоняет раскладку под размер и рисует текущие значения.
struct ReplayMapView: View {
    let data: ReplayData
    let universe: ReplayUniverse
    let values: [Double]
    let cap: Double
    let highlight: Set<String>
    @State private var cache = ReplayLayoutCache()

    var body: some View {
        GeometryReader { geo in
            let layout = cache.layout(for: geo.size, key: data.index + "\(data.tickers.count)\(data.dates.first ?? "")",
                                      tickers: data.tickers, universe: universe, data: data)
            ReplayMapCanvas(layout: layout, values: values, cap: cap, highlight: highlight)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Лента подписей над картой: «NVDA +24 % · Earnings».
struct ReplayCaptionRibbon: View {
    let lines: [ReplayCaptionLine]
    var fontSize: CGFloat = 14

    var body: some View {
        VStack(spacing: 4) {
            ForEach(lines) { line in
                HStack(spacing: 6) {
                    Image(systemName: line.positive ? "arrow.up.right" : "arrow.down.right")
                        .font(.system(size: fontSize * 0.85, weight: .semibold))
                        .foregroundColor(Theme.changeColor(line.positive ? 1 : -1))
                    Text(verbatim: line.text)
                        .font(Theme.ui(.subheadline, weight: .medium))
                        .foregroundColor(Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.bg.opacity(0.88), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.goldLine, lineWidth: 1))
                .opacity(line.opacity)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
    }
}
