import SwiftUI

struct ContentView: View {
    @StateObject private var webSocketManager = WebSocketManager.shared
    @StateObject private var indexStore = IndexStore.shared
    @StateObject private var worldStore = WorldStore.shared
    @State private var path: [String] = []
    @State private var stackToken = UUID()
    @State private var showSettings = false
    @State private var companyLink: CompanyLink?
    #if DEBUG
    @State private var debugScreen: String?
    #endif
    @ObservedObject private var settings = AppSettings.shared
    @State private var tab: AppTab = .markets
    @Environment(\.scenePhase) private var scenePhase

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var splitSelection: String?

    private var hasWorld: Bool { !worldStore.regions.isEmpty }
    private var useSplit: Bool { sizeClass == .regular && hasWorld }

    private func selectIndex(_ id: String?) {
        if let id { indexStore.selectedId = id }
        splitSelection = id
    }

    private var rootContent: some View {
        TabView(selection: $tab) {
            Tab("Markets", systemImage: "globe", value: AppTab.markets) { marketsContent }
            Tab("Watchlists", systemImage: "star", value: AppTab.watchlists) {
                NavigationStack { FavoritesView(isRoot: true) }
            }
            Tab("Portfolio", systemImage: "briefcase", value: AppTab.portfolio) {
                NavigationStack { MyPortfolioView() }
            }
            Tab("Screener", systemImage: "slider.horizontal.3", value: AppTab.screener) {
                NavigationStack { ScreenerView() }
            }
            Tab("More", systemImage: "ellipsis", value: AppTab.more) {
                NavigationStack { MoreView(onSettings: { showSettings = true }) }
            }
        }
        .tint(Theme.gold)
        .toolbarBackground(Theme.bg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .toolbarColorScheme(.dark, for: .tabBar)
    }

    @ViewBuilder private var marketsContent: some View {
        if useSplit {
            NavigationSplitView(columnVisibility: .constant(.all)) {
                IndexSidebar(store: worldStore, selection: $splitSelection,
                             onSelect: { selectIndex($0) }, onHome: { selectIndex(nil) })
            } detail: {
                NavigationStack {
                    if splitSelection == nil {
                        worldHome(onSelect: { selectIndex($0.id) })
                    } else {
                        IndexFlowView(webSocketManager: webSocketManager)
                    }
                }
                .id(splitSelection ?? "home")
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            compactStack
        }
    }

    /// Главная «Мировые рынки» с полосой «Данные на …» / «Нет связи, повторить».
    private func worldHome(onSelect: @escaping (WorldIndex) -> Void) -> some View {
        WorldOverviewView(store: worldStore, onSelect: onSelect)
            .safeAreaInset(edge: .top, spacing: 0) {
                DataStatusBanner(cachedAt: worldStore.cachedAt, offline: worldStore.isOffline) { await worldStore.load() }
            }
    }

    private var compactStack: some View {
        NavigationStack(path: $path) {
            Group {
                if !worldStore.didFinishFirstLoad {
                    LoadingScreen { await worldStore.load() }
                } else if hasWorld {
                    worldHome(onSelect: { index in
                        indexStore.selectedId = index.id
                        path.append(index.id)
                    })
                } else {
                    // Карта мира не загрузилась и кэша нет (первый запуск без связи): показываем S&P 500
                    // из кэша или встроенного снимка — пустого экрана не бывает. Ошибка и «Повторить» — внутри.
                    IndexFlowView(webSocketManager: webSocketManager)
                        .onAppear { if indexStore.selectedId != "sp500" { indexStore.selectedId = "sp500" } }
                }
            }
            .navigationDestination(for: String.self) { _ in
                IndexFlowView(webSocketManager: webSocketManager)
            }
        }
    }

    var body: some View {
        rootContent
        // Смена палитры пересобирает карты (размер плиток карты читают сами) (окно настроек стоит снаружи).
        .id("\(stackToken.uuidString)-\(settings.palette.rawValue)")
        .sheet(isPresented: $showSettings) {
            SettingsView(indices: worldStore.regions.flatMap { $0.indices })
                .presentationSizing(.form)
        }
        #if DEBUG
        .fullScreenCover(item: Binding(get: { debugScreen.map(DebugScreen.init) }, set: { debugScreen = $0?.id })) { screen in
            NavigationStack {
                if screen.id == "portfolios" { PortfoliosView() }
                else if screen.id == "calendar" { CalendarView() }
                else if screen.id == "screener" { ScreenerView() }
                else if screen.id == "favorites" { FavoritesView() }
                else if screen.id == "news" { NewsView() }
                else if screen.id == "eventalerts" { EventAlertsView() }
                else if screen.id == "alerts" { AlertsView() }
                else if screen.id == "smartsection" { ScrollView { CompanySmartMoneySection(ticker: "AAPL").padding(.top, 40) }.themeScreen() }
                else if screen.id == "languages" { LanguagePickerView() }
                else if screen.id == "replay" { ReplayDebugLauncher() }
                else if screen.id == "myportfolio" { MyPortfolioView() }
                else if screen.id == "import" { PfImportView() }
                else if screen.id == "tax" { DebugTaxScreen() }
                else if screen.id == "chat" { AIChatView(autoAsk: AIQuestion.suggested.first) }
                else if screen.id.hasPrefix("portfolio:"), let info = PortfolioStore.shared.info(String(screen.id.dropFirst(10))) {
                    PortfolioDetailView(info: info)
                }
                else if screen.id.hasPrefix("company:") {
                    CompanyDetailView(company: Company(ticker: String(screen.id.dropFirst(8)), name: String(screen.id.dropFirst(8)), marketCap: 0, description: nil, peRatio: nil, volume: nil), webSocketManager: webSocketManager)
                }
            }
            .environmentObject(indexStore)
        }
        #endif
        .background(Theme.bg.ignoresSafeArea())
        .environment(\.goHome, hasWorld ? { tab = .markets; goHome() } : nil)
        .environmentObject(indexStore)
        .task {
            // Список индексов и карта мира грузятся одновременно.
            async let indices: Void = indexStore.loadIfNeeded()
            async let world: Void = worldStore.load()
            _ = await (indices, world)
            #if DEBUG
            // Для проверки на симуляторе: `-openIndex ibex35` сразу открывает карту индекса.
            if let id = UserDefaults.standard.string(forKey: "openIndex"), hasWorld {
                indexStore.selectedId = id
                splitSelection = id
                path.append(id)
            }
            // Для снимков App Store: `-demoPortfolio` / `-demoWatchlist` заполняют портфель и список демо-данными.
            if UserDefaults.standard.bool(forKey: "demoPortfolio") { DebugDemoData.seedPortfolio() }
            if UserDefaults.standard.bool(forKey: "demoWatchlist") { DebugDemoData.seedWatchlist() }
            // `-openTab markets|watchlists|portfolio|screener|more` — сразу открыть вкладку.
            if let raw = UserDefaults.standard.string(forKey: "openTab"), let t = AppTab(rawValue: raw) { tab = t }
            // `-openScreen settings|calendar|screener|portfolios|favorites|portfolio:m_dalio` — сразу открыть экран.
            if let screen = UserDefaults.standard.string(forKey: "openScreen") {
                if screen == "settings" { showSettings = true } else { debugScreen = screen }
            }
            #endif
        }
        .task {
            webSocketManager.connect()
        }
        .onOpenURL { url in handleURL(url) }
        // Нажатие на push-уведомление: ссылка приходит от AppDelegate.
        .onReceive(DeepLinkRouter.shared.$url.compactMap { $0 }) { _ in processPendingLink() }
        .onChange(of: worldStore.didFinishFirstLoad) { _, _ in processPendingLink() }
        .sheet(item: $companyLink) { link in
            NavigationStack {
                CompanyDetailView(company: Company(ticker: link.id, name: link.id, marketCap: 0, description: nil, peRatio: nil, volume: nil),
                                  webSocketManager: webSocketManager)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { companyLink = nil } } }
            }
            .environmentObject(indexStore)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && worldStore.didFinishFirstLoad {
                Task { await worldStore.load() }
            }
        }
        .onDisappear {
            webSocketManager.disconnect()
        }
    }

    /// sp500heatmap://index/<id> открывает карту индекса, company/<тикер> — карточку компании, home — главный экран.
    private func handleURL(_ url: URL) {
        // CSV из Файлов / Почты («Открыть в…») — на импорт в «Портфеле».
        if url.isFileURL {
            tab = .portfolio
            PfImportRouter.shared.open(url)
            return
        }
        guard url.scheme == "sp500heatmap" else { return }
        if let host = url.host, let t = AppTab(rawValue: host) {
            tab = t
        } else if url.host == "index", let id = url.pathComponents.dropFirst().first, hasWorld {
            tab = .markets
            indexStore.selectedId = id
            if useSplit { splitSelection = id } else { path = [id] }
        } else if url.host == "company", let ticker = url.pathComponents.dropFirst().first {
            companyLink = CompanyLink(id: ticker)
        } else if url.host == "home" {
            tab = .markets
            goHome()
        }
    }

    /// Ссылка из уведомления на индекс ждёт, пока загрузятся индексы (холодный старт).
    private func processPendingLink() {
        guard let url = DeepLinkRouter.shared.url else { return }
        if url.host == "index" && !hasWorld {
            if worldStore.didFinishFirstLoad { DeepLinkRouter.shared.url = nil }
            return
        }
        DeepLinkRouter.shared.url = nil
        handleURL(url)
    }

    // Rebuilding the stack drops every pushed level at once (pop to root).
    private func goHome() {
        if useSplit {
            selectIndex(nil)
            Task { await worldStore.load() }
            return
        }
        path = []
        stackToken = UUID()
        Task { await worldStore.load() }
    }
}

// The S&P-style flow of one index: loads its hierarchy and shows the sector map.
struct IndexFlowView: View {
    @ObservedObject var webSocketManager: WebSocketManager
    @StateObject private var networkService = NetworkService.shared
    @StateObject private var performanceStore = PerformanceStore.shared
    @EnvironmentObject private var indexStore: IndexStore
    @State private var sectors: [Sector] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Показаны данные из кэша или встроенного снимка: с какого времени.
    @State private var cachedAt: Date?
    /// Свежие данные получить не удалось, показан кэш.
    @State private var offline = false

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 0) {
                    HStack { HomeButton(); Spacer() }
                        .padding(.horizontal)
                        .padding(.top, 8)
                    LoadingScreen { await loadData() }
                }
                .themeScreen()
                .navigationBarHidden(true)
            } else if let error = errorMessage {
                VStack {
                    HStack { HomeButton(); Spacer() }
                        .padding(.horizontal)
                    Spacer()
                    Text("Error")
                        .font(Theme.serif(.title2))
                        .foregroundColor(Theme.text)
                    Text(error)
                        .font(Theme.ui(.caption))
                        .foregroundColor(Theme.muted)
                    Button("Retry") {
                        Task { await loadData() }
                    }
                    .buttonStyle(OutlinedButtonStyle())
                    Spacer()
                }
                .themeScreen()
                .navigationBarHidden(true)
            } else {
                SectorsHeatmapView(sectors: sectors, webSocketManager: webSocketManager, performanceStore: performanceStore)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            DataStatusBanner(cachedAt: cachedAt, offline: offline) {
                                async let world: Void = WorldStore.shared.load()
                                async let index: Void = loadData()
                                _ = await (world, index)
                            }
                            if indexStore.selectedId == "crypto50" { CryptoInfoBar() }
                        }
                    }
            }
        }
        .task(id: indexStore.selectedId) {
            await indexStore.loadIfNeeded()
            await loadData()
        }
        .task(id: indexStore.selectedId) {
            // Крипта торгуется круглосуточно: сервер берёт цены у CoinLore раз в минуту — столько же и здесь.
            guard indexStore.selectedId == "crypto50" else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                await performanceStore.refreshQuietly(index: indexStore.apiIndexId)
            }
        }
    }

    private func loadData() async {
        errorMessage = nil
        sectors = []
        offline = false
        cachedAt = nil
        let indexId = indexStore.apiIndexId
        let key = indexStore.selectedId

        // Сначала последний удачный ответ с диска; на первом запуске S&P 500 — встроенный снимок.
        var haveCache = false
        if let cached = DiskCache.load([Sector].self, key: "hier_" + key), !cached.value.isEmpty {
            sectors = cached.value
            cachedAt = cached.savedAt
            haveCache = true
        } else if let bundled = BundledSnapshot.load(index: key), !bundled.hierarchy.isEmpty {
            sectors = bundled.hierarchy
            cachedAt = bundled.date ?? Date(timeIntervalSince1970: 0)
            haveCache = true
        }
        isLoading = !haveCache

        // Performance loads in parallel with the hierarchy.
        Task { await performanceStore.reload(index: indexId) }

        do {
            let fetchedSectors = try await networkService.fetchMarketHierarchy(index: indexId, timeout: haveCache ? 12 : 30)
            guard !Task.isCancelled, indexId == indexStore.apiIndexId else { return }
            self.sectors = fetchedSectors
            self.cachedAt = nil
            self.isLoading = false
            DiskCache.save(fetchedSectors, key: "hier_" + key)
        } catch {
            guard !Task.isCancelled, indexId == indexStore.apiIndexId else { return }
            if haveCache {
                self.offline = true      // кэш остаётся на экране, сверху «Нет связи, повторить»
            } else {
                self.errorMessage = error.localizedDescription
            }
            self.isLoading = false
        }
    }
}

#Preview {
    ContentView()
}

#if DEBUG
private struct DebugScreen: Identifiable { let id: String }
#endif

struct CompanyLink: Identifiable { let id: String }

// Ошибка загрузки с кнопкой «Повторить»; во время повтора — снова «Загрузка».
struct ErrorScreen: View {
    let retry: () async -> Void
    @State private var retrying = false

    var body: some View {
        if retrying {
            LoadingScreen(retry: retry)
        } else {
            VStack(spacing: 12) {
                Text("Error")
                    .font(Theme.serif(.title2))
                    .foregroundColor(Theme.text)
                Button("Retry") {
                    retrying = true
                    Task {
                        await retry()
                        retrying = false
                    }
                }
                .buttonStyle(OutlinedButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themeScreen()
        }
    }
}

// «Загрузка» с кнопкой «Повторить», которая появляется через 10 секунд ожидания.
struct LoadingScreen: View {
    let retry: () async -> Void
    @State private var showRetry = false

    var body: some View {
        VStack(spacing: 16) {
            ProgressView("Loading data...")
                .font(Theme.ui(.footnote))
                .foregroundColor(Theme.muted)
            if showRetry {
                Button("Retry") {
                    showRetry = false
                    Task { await retry() }
                }
                .buttonStyle(OutlinedButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themeScreen()
        .task(id: showRetry) {
            guard !showRetry else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { showRetry = true }
        }
    }
}

enum AppTab: String {
    case markets, watchlists, portfolio, screener, more
}

#if DEBUG
/// Демо-данные для снимков App Store (только Debug).
@MainActor
enum DebugDemoData {
    static func seedPortfolio() {
        let store = MyPortfolioStore.shared
        for p in store.all { store.delete(p.id) }
        let cal = Calendar(identifier: .gregorian)
        func d(_ monthsAgo: Int) -> Date { cal.date(byAdding: .month, value: -monthsAgo, to: Date()) ?? Date() }
        // (тикер, индекс, валюта, количество, цена покупки, месяцев назад)
        let rows: [(String, String, String, Double, Double, Int)] = [
            ("AAPL", "sp500", "USD", 40, 172, 22), ("MSFT", "sp500", "USD", 18, 340, 20),
            ("NVDA", "sp500", "USD", 60, 48, 24), ("AMZN", "sp500", "USD", 30, 128, 18),
            ("SAN.MC", "ibex35", "EUR", 1200, 3.9, 16), ("ITX.MC", "ibex35", "EUR", 150, 35.5, 14),
            ("IBE.MC", "ibex35", "EUR", 400, 11.8, 12), ("BBVA.MC", "ibex35", "EUR", 500, 8.7, 10),
        ]
        var p = store.create(name: AppLanguage.string("My portfolio"), base: .EUR)
        p.transactions = rows.map { MyPortfolio.Transaction(ticker: $0.0, indexId: $0.1, type: .buy, date: d($0.5), quantity: $0.3, price: $0.4, currency: $0.2) }
        // `-demoMulti`: ещё сделки с продажей и дивидендами и второй портфель (для проверки нескольких портфелей).
        if UserDefaults.standard.bool(forKey: "demoMulti") {
            p.transactions.append(.init(ticker: "AAPL", indexId: "sp500", type: .sell, date: d(8), quantity: 10, price: 210, currency: "USD", fee: 1))
            p.transactions.append(.init(ticker: "AAPL", indexId: "sp500", type: .dividend, date: d(6), quantity: 30, price: 0.25, currency: "USD", tax: 1.1))
            p.transactions.append(.init(ticker: "SAN.MC", indexId: "ibex35", type: .dividend, date: d(5), quantity: 1200, price: 0.1, currency: "EUR", tax: 22.8))
        }
        // `-demoTax`: продажи в этом и прошлом году, убыток с повторной покупкой и дивиденды с удержанием (для экрана «Налоги»).
        if UserDefaults.standard.bool(forKey: "demoTax") {
            func day(_ s: String) -> Date { PfDay.date(s) ?? Date() }
            let y = Int(PfDay.today.prefix(4)) ?? 2026
            p.transactions += [
                .init(ticker: "AAPL", indexId: "sp500", type: .sell, date: day("\(y)-03-10"), quantity: 15, price: 205, currency: "USD", fee: 1),
                .init(ticker: "NVDA", indexId: "sp500", type: .sell, date: day("\(y)-05-12"), quantity: 20, price: 118, currency: "USD", fee: 1),
                .init(ticker: "AMZN", indexId: "sp500", type: .sell, date: day("\(y)-06-03"), quantity: 10, price: 105, currency: "USD", fee: 1),
                .init(ticker: "AMZN", indexId: "sp500", type: .buy, date: day("\(y)-06-20"), quantity: 10, price: 108, currency: "USD"),
                .init(ticker: "SAN.MC", indexId: "ibex35", type: .sell, date: day("\(y)-02-14"), quantity: 300, price: 4.9, currency: "EUR", fee: 2),
                .init(ticker: "AAPL", indexId: "sp500", type: .dividend, date: day("\(y)-02-14"), quantity: 25, price: 0.25, currency: "USD", tax: 0.94),
                .init(ticker: "AAPL", indexId: "sp500", type: .dividend, date: day("\(y)-08-15"), quantity: 25, price: 0.26, currency: "USD", tax: 0.98),
                .init(ticker: "SAN.MC", indexId: "ibex35", type: .dividend, date: day("\(y)-04-30"), quantity: 900, price: 0.1, currency: "EUR", tax: 17.1),
                .init(ticker: "IBE.MC", indexId: "ibex35", type: .dividend, date: day("\(y)-07-05"), quantity: 400, price: 0.5, currency: "EUR", tax: 38),
            ]
        }
        store.update(p)
        store.selectedId = p.id
        if UserDefaults.standard.bool(forKey: "demoMulti") {
            var q = store.create(name: "Retirement", base: .USD)
            let more: [(String, String, String, Double, Double, Int)] = [
                ("KO", "sp500", "USD", 80, 58, 20), ("JNJ", "sp500", "USD", 25, 160, 18), ("TSLA", "sp500", "USD", 12, 240, 9),
            ]
            q.transactions = more.map { MyPortfolio.Transaction(ticker: $0.0, indexId: $0.1, type: .buy, date: d($0.5), quantity: $0.3, price: $0.4, currency: $0.2) }
            store.update(q)
            store.selectedId = p.id
            store.showAll = UserDefaults.standard.bool(forKey: "demoCombined")
        }
    }

    static func seedWatchlist() {
        let f = FavoritesStore.shared
        let items: [(String, String, String)] = [("TSLA", "Tesla", "sp500"), ("META", "Meta Platforms", "sp500"), ("GOOGL", "Alphabet", "sp500"), ("TEF.MC", "Telefónica", "ibex35"), ("REP.MC", "Repsol", "ibex35")]
        for it in items where !f.contains(it.0) { f.toggle(ticker: it.0, name: it.1, indexId: it.2) }
    }
}
#endif
