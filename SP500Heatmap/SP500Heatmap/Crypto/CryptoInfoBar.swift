import SwiftUI

// Строки крипто-экрана — каталог Crypto12.xcstrings (table "Crypto12").
// Источники и их условия (проверены 10.12.2026): цены и капитализация — CoinLore, подпись
// «Data provided by CoinLore» со ссылкой рядом с данными; индекс страха и жадности — alternative.me,
// подпись «Data: alternative.me» со ссылкой рядом с показателем. Подписи не переводим: это названия источников.
func cx(_ key: String) -> String { AppLanguage.string(key, table: "Crypto12") }

struct FearGreed: Decodable, Equatable {
    let value: Int
    let classification: String
    let previous: Int?
    let updated: Int
}

extension NetworkService {
    func fetchFearGreed() async throws -> FearGreed {
        guard let url = URL(string: "\(Config.baseURL)/api/v1/crypto/feargreed") else { throw NetworkError.invalidURL }
        let data = try await fetchData(url, timeout: 15)
        return try JSONDecoder().decode(FearGreed.self, from: data)
    }
}

enum CryptoSources {
    static let coinLore = URL(string: "https://www.coinlore.com")!
    static let alternativeMe = URL(string: "https://alternative.me/crypto/fear-and-greed-index/")!
}

/// Подпись источника крипто-цен со ссылкой (обязательна по условиям CoinLore).
struct CoinLoreAttribution: View {
    var body: some View {
        Link(destination: CryptoSources.coinLore) {
            Text(verbatim: "Data provided by CoinLore").underline()
        }
        .font(Theme.ui(.caption2))
        .foregroundColor(Theme.muted)
    }
}

/// Полоса над картой крипты: индекс страха и жадности, «цены каждую минуту», подписи источников и строка о риске.
struct CryptoInfoBar: View {
    @State private var fng: FearGreed?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let fng {
                    Text(cx("crypto.fng.title"))
                        .font(Theme.ui(.caption, weight: .semibold))
                        .foregroundColor(Theme.text)
                    Text(verbatim: "\(fng.value)")
                        .font(Theme.ui(.caption, weight: .bold))
                        .foregroundColor(Self.color(fng.value))
                    Text(Self.label(fng.value))
                        .font(Theme.ui(.caption))
                        .foregroundColor(Self.color(fng.value))
                    GaugeBar(value: fng.value)
                        .frame(width: 54, height: 5)
                    Link(destination: CryptoSources.alternativeMe) {
                        Text(verbatim: "Data: alternative.me").underline()
                    }
                    .font(Theme.ui(.caption2))
                    .foregroundColor(Theme.muted)
                } else {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.caption2)
                        .foregroundColor(Theme.ok)
                    Text(cx("crypto.live"))
                        .font(Theme.ui(.caption2))
                        .foregroundColor(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if fng != nil {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.caption2)
                        .foregroundColor(Theme.ok)
                    Text(cx("crypto.live"))
                        .font(Theme.ui(.caption2))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                CoinLoreAttribution()
            }
            Text(cx("crypto.risk"))
                .font(Theme.ui(.caption2))
                .foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(Theme.bg2)
        .task {
            while !Task.isCancelled {
                if let v = try? await NetworkService.shared.fetchFearGreed() { fng = v }
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    static func label(_ v: Int) -> String {
        switch v {
        case ..<25: return cx("crypto.fng.extremeFear")
        case ..<46: return cx("crypto.fng.fear")
        case ..<55: return cx("crypto.fng.neutral")
        case ..<76: return cx("crypto.fng.greed")
        default: return cx("crypto.fng.extremeGreed")
        }
    }

    static func color(_ v: Int) -> Color {
        // страх — красный, жадность — зелёный (как на тепловой карте: -3 % … +3 %)
        Theme.changeColor((Double(v) - 50) / 50 * 3)
    }

    private struct GaugeBar: View {
        let value: Int
        var body: some View {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.chip)
                    Capsule().fill(CryptoInfoBar.color(value))
                        .frame(width: max(4, g.size.width * CGFloat(min(max(value, 0), 100)) / 100))
                }
            }
        }
    }
}
