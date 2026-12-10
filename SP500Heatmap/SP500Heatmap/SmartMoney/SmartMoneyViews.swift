import SwiftUI

// MARK: Легенда режима «Умные деньги» (под чипами периода)

/// Шкала −1…+1, переключатель 30/90 дней и состояние загрузки. Загрузку запускает сама.
struct SmartMoneyLegend: View {
    @ObservedObject private var store = SmartMoneyStore.shared
    @EnvironmentObject private var indexStore: IndexStore

    var body: some View {
        let index = indexStore.selectedId
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("Selling", tableName: "Smart12")
                LinearGradient(colors: ColorMetric.smartMoney.legendStops, startPoint: .leading, endPoint: .trailing)
                    .frame(height: 8)
                    .clipShape(Capsule())
                Text("Buying", tableName: "Smart12")
            }
            .font(Theme.ui(.caption2))
            .foregroundColor(Theme.muted)
            HStack(spacing: 6) {
                DaysSwitch(font: .caption2)
                Spacer(minLength: 4)
                switch store.state(index: index) {
                case .loading:
                    ProgressView().controlSize(.mini)
                case .failed:
                    Button { Task { await store.load(index: index, force: true) } } label: {
                        Text("Couldn't load. Retry", tableName: "Smart12")
                            .font(Theme.ui(.caption2, weight: .medium))
                            .foregroundColor(Theme.gold)
                    }
                    .buttonStyle(.plain)
                case .idle:
                    if let asOf = localizedShortDate(store.asOf(index: index)) {
                        Text(verbatim: asOf).font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 2)
        .task(id: "\(index)|\(store.days)") { await store.load(index: index) }
    }
}

/// Переключатель 30 / 90 дней (общий для карты и карточки компании).
struct DaysSwitch: View {
    var font: Font.TextStyle = .caption
    @ObservedObject private var store = SmartMoneyStore.shared

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SmartMoneyStore.dayOptions, id: \.self) { d in
                Button { store.days = d } label: {
                    Text(String(format: AppLanguage.string("%lld days", table: "Smart12"), d))
                        .font(Theme.ui(font, weight: .medium))
                        .themeChip(selected: store.days == d)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Значок «были покупки инсайдеров» в углу плитки.
struct InsiderBuyBadge: View {
    var body: some View {
        Image(systemName: "person.fill.badge.plus")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.white)
            .padding(3)
            .background(Circle().fill(Color.black.opacity(0.45)))
            .accessibilityLabel(Text("Insider buying", tableName: "Smart12"))
    }
}

// MARK: Раздел «Кто покупает и продаёт» в карточке компании

struct CompanySmartMoneySection: View {
    let ticker: String
    @ObservedObject private var store = SmartMoneyStore.shared
    @State private var transactions: [SmartTransaction] = []
    @State private var phase: Phase = .loading
    @State private var link: SafariLink?

    private enum Phase { case loading, loaded, failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Who is buying and selling", tableName: "Smart12")
                .font(Theme.serif(.title3))
                .foregroundColor(Theme.text)
            HStack { DaysSwitch(); Spacer() }
            VStack(spacing: 0) {
                switch phase {
                case .loading:
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 16)
                case .failed:
                    VStack(spacing: 8) {
                        Text("Couldn't load the trades.", tableName: "Smart12")
                            .font(Theme.ui(.footnote)).foregroundColor(Theme.muted)
                        Button { Task { await load() } } label: { Text("Retry") }
                            .buttonStyle(OutlinedButtonStyle())
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                case .loaded:
                    if transactions.isEmpty {
                        Text("No reported trades in this period.", tableName: "Smart12")
                            .font(Theme.ui(.footnote)).foregroundColor(Theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    } else {
                        ForEach(Array(transactions.enumerated()), id: \.element.id) { i, t in
                            if i > 0 { Divider().overlay(Theme.line) }
                            row(t)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .panelCard()
            Text("Data from public reports, with a delay.", tableName: "Smart12")
                .font(Theme.ui(.caption2))
                .foregroundColor(Theme.muted)
        }
        .padding(.horizontal)
        .task(id: "\(ticker)|\(store.days)") { await load() }
        .sheet(item: $link) { SafariView(url: $0.url).ignoresSafeArea() }
    }

    private func sourceTitle(_ s: String) -> String {
        switch s {
        case "insider": return AppLanguage.string("Insider", table: "Smart12")
        case "congress": return AppLanguage.string("Congress", table: "Smart12")
        case "guru": return AppLanguage.string("Fund", table: "Smart12")
        default: return s
        }
    }

    private func row(_ t: SmartTransaction) -> some View {
        let detail = [t.role,
                      t.shares.map { formatCompact($0) + " " + AppLanguage.string("shares", table: "Smart12") },
                      t.valueUSD.map { "$" + formatCompact($0) }].compactMap { $0 }.joined(separator: " · ")
        let action = AppLanguage.string(t.isBuy ? "Bought" : "Sold", table: "Smart12")
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: t.isBuy ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
                .foregroundColor(t.isBuy ? Theme.ok : Theme.danger)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: t.who).font(Theme.ui(.subheadline, weight: .medium)).foregroundColor(Theme.text)
                Text(verbatim: sourceTitle(t.source) + " · " + action + " · " + (localizedShortDate(t.date) ?? t.date))
                    .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                if !detail.isEmpty {
                    Text(verbatim: detail).font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                }
            }
            Spacer(minLength: 4)
            if let u = t.sourceURL {
                Button { link = SafariLink(url: u) } label: {
                    Image(systemName: "arrow.up.right.square").foregroundColor(Theme.gold)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Open source document", tableName: "Smart12"))
            }
        }
        .padding(.vertical, 10)
    }

    private func load() async {
        let days = store.days
        phase = .loading
        do {
            let r = try await NetworkService.shared.fetchSmartTransactions(ticker: ticker, days: days)
            guard !Task.isCancelled else { return }
            transactions = r.transactions.sorted { $0.date > $1.date }
            phase = .loaded
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            #if DEBUG
            transactions = SmartMoneyMock.transactions(ticker, days: days)
            phase = .loaded
            #else
            phase = .failed
            #endif
        }
    }
}
