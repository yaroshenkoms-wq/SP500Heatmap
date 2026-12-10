import SwiftUI

/// Настройки оповещений о событиях: один общий выключатель и свой переключатель на каждый тип.
struct EventAlertsView: View {
    @AppStorage(EventAlertPrefs.masterKey) private var master = false
    @AppStorage(EventAlertPrefs.key(.earnings)) private var earnings = false
    @AppStorage(EventAlertPrefs.key(.exDividend)) private var exDividend = false
    @AppStorage(EventAlertPrefs.key(.high52)) private var high52 = false
    @AppStorage(EventAlertPrefs.key(.low52)) private var low52 = false
    @AppStorage(EventAlertPrefs.key(.insiderBuy)) private var insiderBuy = false
    @ObservedObject private var push = PushManager.shared
    @ObservedObject private var favorites = FavoritesStore.shared
    @ObservedObject private var portfolios = MyPortfolioStore.shared
    @State private var showDenied = false

    /// Выключатель просит разрешение на уведомления, когда его включают.
    private func gated(_ flag: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { flag.wrappedValue }, set: { on in
            guard on else { flag.wrappedValue = false; return }
            Task {
                if await AlertManager.requestPermission() { flag.wrappedValue = true } else { showDenied = true }
            }
        })
    }

    private func toggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            Text(verbatim: title).font(Theme.ui(.subheadline)).foregroundColor(Theme.text)
        }
        .tint(Theme.gold)
        .listRowBackground(Theme.panel)
        .disabled(!master)
    }

    private var stockCount: Int {
        Set(favorites.allItems.map(\.ticker) + portfolios.portfolios.flatMap(\.tickers)).count
    }

    var body: some View {
        List {
            Section {
                Toggle(isOn: gated($master)) {
                    Text("Event alerts", tableName: "Smart12").font(Theme.ui(.subheadline, weight: .medium)).foregroundColor(Theme.text)
                }
                .tint(Theme.gold)
                .listRowBackground(Theme.panel)
            } footer: {
                Text("Alerts cover stocks in your favorites and portfolio. Turn this off to stop all event alerts.", tableName: "Smart12")
                    .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
            }
            Section {
                toggle(AppLanguage.string("Day before an earnings report", table: "Smart12"), $earnings)
                toggle(AppLanguage.string("Day before an ex-dividend date", table: "Smart12"), $exDividend)
                toggle(AppLanguage.string("New 52-week high", table: "Smart12"), $high52)
                toggle(AppLanguage.string("New 52-week low", table: "Smart12"), $low52)
                toggle(AppLanguage.string("Insider purchase", table: "Smart12"), $insiderBuy)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: AppLanguage.string("Stocks covered: %lld", table: "Smart12"), stockCount))
                    if push.status != .active {
                        Text("These alerts need push notifications, which are not active right now.", tableName: "Smart12")
                    }
                }
                .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .themeScreen()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Event alerts", tableName: "Smart12").font(Theme.serif(.title3)).foregroundColor(Theme.text)
            }
        }
        .themeNavBar()
        .alert("Notifications are off", isPresented: $showDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow notifications for this app in iOS Settings to get alerts.")
        }
    }
}

/// Блок «Ближайшие события» над списком избранного: полоса карточек и вход в настройки.
struct UpcomingEventsSection: View {
    let tickers: [String]
    @StateObject private var store = EventsStore()
    @State private var showSettings = false

    private static func relative(_ e: MarketEvent) -> String {
        switch e.daysAway() {
        case 0?: return AppLanguage.string("Today", table: "Smart12")
        case 1?: return AppLanguage.string("Tomorrow", table: "Smart12")
        case let d?: return String(format: AppLanguage.string("In %lld d", table: "Smart12"), d)
        case nil: return e.date
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Upcoming events", tableName: "Smart12")
                    .font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                Spacer()
                if store.state == .loading { ProgressView().controlSize(.mini) }
                Button { showSettings = true } label: {
                    Image(systemName: "bell.badge").font(.subheadline).foregroundColor(Theme.gold)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Event alerts", tableName: "Smart12"))
            }
            .padding(.horizontal)
            if store.state == .failed {
                HStack {
                    Text("Couldn't load events.", tableName: "Smart12")
                        .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                    Button { Task { await store.load(tickers: tickers, force: true) } } label: {
                        Text("Retry").font(Theme.ui(.caption, weight: .medium)).foregroundColor(Theme.gold)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal)
            } else if store.events.isEmpty {
                if store.state != .loading {
                    Text("Nothing scheduled in the next 14 days.", tableName: "Smart12")
                        .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                        .padding(.horizontal)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.events) { e in card(e) }
                    }
                    .padding(.horizontal)
                }
            }
        }
        .padding(.vertical, 4)
        .task(id: tickers) { await store.load(tickers: tickers) }
        .sheet(isPresented: $showSettings) {
            NavigationStack { EventAlertsView() }
        }
    }

    private func card(_ e: MarketEvent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: e.eventKind?.symbol ?? "calendar").font(.caption2).foregroundColor(Theme.gold)
                Text(verbatim: e.ticker).font(Theme.ui(.footnote, weight: .semibold)).foregroundColor(Theme.text)
            }
            Text(verbatim: e.eventKind?.title ?? e.kind)
                .font(Theme.ui(.caption2)).foregroundColor(Theme.text).lineLimit(1)
            Text(verbatim: Self.relative(e) + (e.detail.map { " · " + $0 } ?? ""))
                .font(Theme.ui(.caption2)).foregroundColor(Theme.muted).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.line, lineWidth: 1))
    }
}
