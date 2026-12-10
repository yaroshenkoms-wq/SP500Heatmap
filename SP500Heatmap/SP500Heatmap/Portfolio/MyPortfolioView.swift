import SwiftUI
import UniformTypeIdentifiers

/// Личные портфели: вкладка «Portfolio». Один портфель или «Все портфели вместе».
struct MyPortfolioView: View {
    @ObservedObject private var store = MyPortfolioStore.shared
    @ObservedObject private var market = PfMarketData.shared
    @ObservedObject private var router = PfImportRouter.shared
    @EnvironmentObject private var indexStore: IndexStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("pfCombinedBase") private var combinedBaseRaw = ""
    @AppStorage("pfCombinedBenchmark") private var combinedBenchmark = "sp500"

    @State private var editing: EditorTarget?
    @State private var showNew = false
    @State private var newName = ""
    @State private var newBase: PfBase = .EUR
    @State private var showRename = false
    @State private var renameText = ""
    @State private var showManage = false
    @State private var importRequest: ImportRequest?
    @State private var importMessage: String?
    @State private var confirmDelete = false
    @State private var position: PositionRef?
    @State private var companyRef: CompanyRef?
    @State private var showTax = false

    struct EditorTarget: Identifiable {
        let id = UUID()
        var transaction: MyPortfolio.Transaction?
        var ticker: String?
    }

    struct ImportRequest: Identifiable {
        let id = UUID()
        var url: URL?
    }

    struct PositionRef: Hashable {
        var portfolioId: UUID
        var ticker: String
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.portfolios.isEmpty {
                    emptyState
                } else if store.isCombined {
                    combinedContent
                } else if let portfolio = store.selected {
                    content(portfolio)
                } else {
                    emptyState
                }
            }
            .themeScreen()
            .navigationTitle(Text("Portfolio"))
            .navigationBarTitleDisplayMode(.inline)
            .themeNavBar()
            .toolbar { toolbar }
            .navigationDestination(item: $position) { ref in
                PfPositionView(portfolioId: ref.portfolioId, ticker: ref.ticker)
            }
            .companyDestination($companyRef)
            .navigationDestination(isPresented: $showTax) {
                if store.isCombined {
                    TaxView(portfolios: store.portfolios, title: p12("All portfolios"), base: combinedBase)
                } else if let p = store.selected {
                    TaxView(portfolios: [p], title: p.name, base: p.baseCurrency)
                }
            }
        }
        .tint(Theme.gold)
        .pfLockGate()
        .sheet(item: $editing) { target in
            if let p = store.selected {
                TransactionEditor(portfolio: p, existing: target.transaction, presetTicker: target.ticker)
            }
        }
        .sheet(item: $importRequest) { request in
            PfImportView(url: request.url) { count in
                importMessage = p12f("Imported %lld transactions.", count)
            }
            .environmentObject(indexStore)
        }
        .sheet(isPresented: $showManage) { PfManagePortfoliosView() }
        .alert("New portfolio", isPresented: $showNew) {
            TextField("Portfolio name", text: $newName)
            Button("Cancel", role: .cancel) { newName = "" }
            Button("Create") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                store.create(name: name.isEmpty ? AppLanguage.string("My portfolio") : name, base: newBase)
                newName = ""
            }
        } message: {
            Text("Base currency can be changed later in the portfolio menu.")
        }
        .alert("Rename portfolio", isPresented: $showRename) {
            TextField("Portfolio name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let p = store.selected { store.rename(p.id, to: renameText) } }
        }
        .confirmationDialog("Delete this portfolio?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete portfolio", role: .destructive) { if let p = store.selected { store.delete(p.id) } }
        }
        .alert(importMessage ?? "", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: router.pendingURL) { _, url in
            // Файл «Открыть в…» из Файлов или Почты.
            guard let url else { return }
            importRequest = ImportRequest(url: url)
            router.pendingURL = nil
        }
        .onAppear {
            if let url = router.pendingURL { importRequest = ImportRequest(url: url); router.pendingURL = nil }
        }
        .task { await market.loadCatalog(indices: indexStore.indices) }
    }

    // MARK: панель

    private var combinedBase: PfBase { PfBase(rawValue: combinedBaseRaw) ?? store.portfolios.first?.baseCurrency ?? .EUR }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                ForEach(store.portfolios) { p in
                    Button {
                        store.selectedId = p.id
                        store.showAll = false
                    } label: {
                        Label(p.name, systemImage: (!store.isCombined && p.id == store.selected?.id) ? "checkmark" : "briefcase")
                    }
                }
                if store.portfolios.count > 1 {
                    Divider()
                    Button { store.showAll = true } label: {
                        Label { Text(p12: "All portfolios together") } icon: { Image(systemName: store.isCombined ? "checkmark" : "square.stack.3d.up") }
                    }
                }
                Divider()
                Button { showNew = true } label: { Label("New portfolio", systemImage: "plus") }
                Button { showManage = true } label: {
                    Label { Text(p12: "Manage portfolios") } icon: { Image(systemName: "list.bullet") }
                }
            } label: {
                HStack(spacing: 4) {
                    Group {
                        if store.isCombined { Text(p12: "All portfolios") }
                        else { Text(verbatim: store.selected?.name ?? AppLanguage.string("Portfolio")) }
                    }
                    .font(Theme.ui(.subheadline, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .foregroundColor(Theme.gold)
            }
            .accessibilityIdentifier("portfolioSwitcher")
        }
        if store.isCombined {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker(selection: Binding(get: { combinedBase }, set: { combinedBaseRaw = $0.rawValue })) {
                        ForEach(PfBase.allCases) { Text(verbatim: $0.rawValue).tag($0) }
                    } label: { Text("Base currency") }
                    Button { showTax = true } label: { Label(tx("tax.title"), systemImage: "percent") }
                        .accessibilityIdentifier("taxesLink")
                    Button { showManage = true } label: {
                        Label { Text(p12: "Manage portfolios") } icon: { Image(systemName: "list.bullet") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel(Text("More"))
            }
        } else if let p = store.selected {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editing = EditorTarget() } label: { Image(systemName: "plus") }
                    .accessibilityLabel(Text("Add transaction"))
                    .accessibilityIdentifier("addTransaction")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { renameText = p.name; showRename = true } label: { Label("Rename", systemImage: "pencil") }
                    Picker(selection: Binding(get: { p.baseCurrency }, set: { store.setBase(p.id, $0) })) {
                        ForEach(PfBase.allCases) { Text(verbatim: $0.rawValue).tag($0) }
                    } label: { Text("Base currency") }
                    Divider()
                    Button { importRequest = ImportRequest(url: nil) } label: { Label("Import CSV", systemImage: "square.and.arrow.down") }
                        .accessibilityIdentifier("importCSV")
                    ShareLink(item: PfCSVExport(name: p.name, text: PfCSV.export(p.transactions)),
                              preview: SharePreview(p.name + ".csv")) {
                        Label("Export CSV", systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    Button { showTax = true } label: { Label(tx("tax.title"), systemImage: "percent") }
                        .accessibilityIdentifier("taxesLink")
                    Button { showManage = true } label: {
                        Label { Text(p12: "Manage portfolios") } icon: { Image(systemName: "list.bullet") }
                    }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete portfolio", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel(Text("More"))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "briefcase").font(.system(size: 44)).foregroundColor(Theme.gold)
            Text("Track your own portfolio").font(Theme.serif(.title2)).foregroundColor(Theme.text)
            Text("Add buys, sells and dividends to see value, profit, allocation and performance against an index.")
                .font(Theme.ui(.subheadline)).foregroundColor(Theme.muted).multilineTextAlignment(.center)
            Picker("Base currency", selection: $newBase) {
                ForEach(PfBase.allCases) { Text(verbatim: $0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            Button {
                store.create(name: AppLanguage.string("My portfolio"), base: newBase)
            } label: { Text("Create portfolio") }
                .buttonStyle(OutlinedButtonStyle())
                .accessibilityIdentifier("createPortfolio")
            Button { importRequest = ImportRequest(url: nil) } label: { Label("Import CSV", systemImage: "square.and.arrow.down") }
                .buttonStyle(OutlinedButtonStyle())
        }
        .padding(32)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: содержимое: один портфель

    private func result(_ p: MyPortfolio) -> PfResult {
        PfCalc.compute(transactions: p.transactions, base: p.baseCurrency, fx: market.fx,
                       quotes: market.quotes, meta: market.meta, method: PfLotMethod.display)
    }

    @ViewBuilder
    private func content(_ p: MyPortfolio) -> some View {
        let r = result(p)
        ScrollView {
            VStack(spacing: 12) {
                if p.transactions.isEmpty {
                    emptyPortfolio(p)
                } else if sizeClass == .regular {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 12) {
                            PfSummaryCard(result: r, base: p.baseCurrency)
                            PfHoldingsList(holdings: r.holdings, base: p.baseCurrency) { position = PositionRef(portfolioId: p.id, ticker: $0) }
                            transactionsLink(p)
                        }
                        .frame(maxWidth: .infinity)
                        VStack(spacing: 12) {
                            PfPerformanceCard(portfolio: p)
                            PfTreemapCard(holdings: r.holdings) { openCompany($0) }
                            PfAllocationCard(holdings: r.holdings, base: p.baseCurrency)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    PfSummaryCard(result: r, base: p.baseCurrency)
                    #if DEBUG
                    // Снимки App Store (`-demoPortfolio`): карта портфеля сразу под сводкой.
                    if UserDefaults.standard.bool(forKey: "demoPortfolio") { PfTreemapCard(holdings: r.holdings) { openCompany($0) } }
                    #endif
                    PfPerformanceCard(portfolio: p)
                    PfHoldingsList(holdings: r.holdings, base: p.baseCurrency) { position = PositionRef(portfolioId: p.id, ticker: $0) }
                    #if DEBUG
                    if !UserDefaults.standard.bool(forKey: "demoPortfolio") { PfTreemapCard(holdings: r.holdings) { openCompany($0) } }
                    #else
                    PfTreemapCard(holdings: r.holdings) { openCompany($0) }
                    #endif
                    PfAllocationCard(holdings: r.holdings, base: p.baseCurrency)
                    transactionsLink(p)
                }
                if !p.transactions.isEmpty {
                    PortfolioInsightView(holdings: r.holdings.map(PortfolioInsightHolding.init))
                    AskAIButton(question: .portfolio, suggestions: [.portfolio, .marketToday, .compare("AAPL", "MSFT")])
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                footer
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable { await market.refresh(p, indices: indexStore.indices) }
        .task(id: refreshKey(p)) { await market.refresh(p, indices: indexStore.indices) }
    }

    private func openCompany(_ h: PfHolding) {
        let ref = CompanyRef(ticker: h.ticker, name: h.name.isEmpty ? h.ticker : h.name, index: h.indexId.isEmpty ? nil : h.indexId)
        prepareCompany(ref, store: indexStore)
        companyRef = ref
    }

    private func refreshKey(_ p: MyPortfolio) -> String {
        p.id.uuidString + "|" + p.baseCurrency.rawValue + "|" + p.tickers.joined(separator: ",")
    }

    // MARK: содержимое: все портфели вместе

    /// Все сделки всех портфелей как один условный портфель (для загрузки цен и графика).
    private var combinedPortfolio: MyPortfolio {
        let list = store.portfolios
        var p = MyPortfolio(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A11C") ?? UUID(), name: "All",
                            baseCurrency: combinedBase, transactions: list.flatMap(\.transactions), benchmark: combinedBenchmark)
        p.updated = 0
        return p
    }

    private var combinedContent: some View {
        let list = store.portfolios
        let base = combinedBase
        let parts = list.map { ($0, PfCalc.compute(transactions: $0.transactions, base: base, fx: market.fx, quotes: market.quotes,
                                                   meta: market.meta, method: PfLotMethod.display)) }
        let total = PfCalc.combine(parts.map(\.1))
        let all = combinedPortfolio
        return ScrollView {
            VStack(spacing: 12) {
                PfSummaryCard(result: total, base: base)
                PfByPortfolioCard(parts: parts.map { PfByPortfolioCard.Part(portfolio: $0.0, result: $0.1) }, base: base, total: total.summary.value) { id in
                    store.selectedId = id
                    store.showAll = false
                }
                PfPerformanceCard(portfolio: all) { combinedBenchmark = $0 }
                PfHoldingsList(holdings: total.holdings, base: base) { ticker in
                    if let h = total.holdings.first(where: { $0.ticker == ticker }) { openCompany(h) }
                }
                PfTreemapCard(holdings: total.holdings) { openCompany($0) }
                PfAllocationCard(holdings: total.holdings, base: base)
                footer
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable { await market.refresh(all, indices: indexStore.indices) }
        .task(id: refreshKey(all) + String(all.transactions.count)) { await market.refresh(all, indices: indexStore.indices) }
    }

    private func emptyPortfolio(_ p: MyPortfolio) -> some View {
        VStack(spacing: 12) {
            Text("No transactions yet").font(Theme.ui(.headline)).foregroundColor(Theme.text)
            Text(p12: "Add your first buy, or import a CSV export from your broker.")
                .font(Theme.ui(.subheadline)).foregroundColor(Theme.muted).multilineTextAlignment(.center)
            HStack {
                Button { editing = EditorTarget() } label: { Label("Add transaction", systemImage: "plus") }
                    .buttonStyle(OutlinedButtonStyle())
                Button { importRequest = ImportRequest(url: nil) } label: { Label("Import CSV", systemImage: "square.and.arrow.down") }
                    .buttonStyle(OutlinedButtonStyle())
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .panelCard()
    }

    private func transactionsLink(_ p: MyPortfolio) -> some View {
        NavigationLink {
            PfTransactionsView(portfolioId: p.id)
        } label: {
            HStack {
                Text("Transactions").font(Theme.ui(.subheadline, weight: .medium))
                Spacer()
                Text(verbatim: "\(p.transactions.count)").foregroundColor(Theme.muted)
                Image(systemName: "chevron.right").font(.caption).foregroundColor(Theme.muted)
            }
            .foregroundColor(Theme.text)
            .padding(14)
            .panelCard()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transactionsLink")
    }

    private var footer: some View {
        VStack(spacing: 4) {
            if store.cloudSkipped {
                Text("This portfolio is too large for iCloud sync and is kept on this device only.")
                    .foregroundColor(Theme.gold)
            }
            Text("Prices are daily closes and may be delayed. Currency conversion uses daily exchange rates. Not investment advice.")
        }
        .font(Theme.ui(.caption2))
        .foregroundColor(Theme.muted)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }
}

/// Файл CSV для «Поделиться».
struct PfCSVExport: Transferable {
    let name: String
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { item in
            let safe = item.name.replacingOccurrences(of: "/", with: "-")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe + ".csv")
            try item.text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}

// MARK: Итоговая карточка

struct PfSummaryCard: View {
    let result: PfResult
    let base: PfBase

    var body: some View {
        let s = result.summary
        let code = base.rawValue
        VStack(alignment: .leading, spacing: 12) {
            Text("Market value").font(Theme.ui(.caption)).foregroundColor(Theme.muted)
            Text(verbatim: pfMoney(s.value, code))
                .font(Theme.serif(.largeTitle)).foregroundColor(Theme.text)
                .minimumScaleFactor(0.6).lineLimit(1)
                .accessibilityIdentifier("portfolioValue")
            HStack(spacing: 6) {
                Text(verbatim: pfMoney(s.todayChange, code, signed: true))
                Text(verbatim: pfSignedPercent(s.todayPct))
                Text("today").foregroundColor(Theme.muted)
            }
            .font(Theme.ui(.subheadline, weight: .medium))
            .foregroundColor(Theme.changeColor(s.todayChange))
            Divider().overlay(Theme.line)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    stat(Text("Total profit / loss"), money: s.totalPL, pct: s.totalPLPct)
                    stat(Text("Unrealized"), money: s.unrealized, pct: s.unrealizedPct)
                }
                GridRow {
                    stat(Text("Realized"), money: s.realized, pct: nil)
                    stat(Text("Dividends received"), money: s.dividends, pct: nil, colored: false)
                }
                GridRow {
                    stat(Text("Expected dividends per year"), money: s.expectedAnnualDividends, pct: nil, colored: false)
                    stat(Text("Invested"), money: s.invested, pct: nil, colored: false)
                }
                if s.withholding > 0 {
                    GridRow {
                        stat(Text(p12: "Dividend tax withheld"), money: s.withholding, pct: nil, colored: false)
                        Color.clear.frame(height: 1)
                    }
                }
            }
            if s.missingPrices > 0 {
                Text(verbatim: pfText("No price for %lld holdings yet.", s.missingPrices))
                    .font(Theme.ui(.caption2)).foregroundColor(Theme.gold)
            }
            if s.missingFX {
                Text("Some exchange rates are missing; amounts in other currencies are shown unconverted.")
                    .font(Theme.ui(.caption2)).foregroundColor(Theme.gold)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCard()
    }

    private func stat(_ title: Text, money: Double, pct: Double?, colored: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title.font(Theme.ui(.caption)).foregroundColor(Theme.muted).lineLimit(2)
            Text(verbatim: pfMoney(money, base.rawValue, signed: colored))
                .font(Theme.ui(.subheadline, weight: .semibold))
                .foregroundColor(colored ? Theme.changeColor(money) : Theme.text)
                .minimumScaleFactor(0.7).lineLimit(1)
            if let pct {
                Text(verbatim: pfSignedPercent(pct)).font(Theme.ui(.caption)).foregroundColor(Theme.changeColor(pct))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Позиции

struct PfHoldingsList: View {
    let holdings: [PfHolding]
    let base: PfBase
    var onTap: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Holdings").font(Theme.ui(.headline)).foregroundColor(Theme.text).padding(14)
            if holdings.isEmpty {
                Text("No open positions.").font(Theme.ui(.subheadline)).foregroundColor(Theme.muted)
                    .padding([.horizontal, .bottom], 14)
            }
            ForEach(holdings) { h in
                Divider().overlay(Theme.line)
                Button { onTap(h.ticker) } label: { row(h) }
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCard()
    }

    private func row(_ h: PfHolding) -> some View {
        let code = base.rawValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: h.ticker).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                    if !h.name.isEmpty {
                        Text(verbatim: h.name).font(Theme.ui(.caption)).foregroundColor(Theme.muted).lineLimit(1)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: h.value.map { pfMoney($0, code) } ?? "—")
                        .font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                    if let u = h.unrealized, let p = h.unrealizedPct {
                        Text(verbatim: pfMoney(u, code, signed: true) + " · " + pfSignedPercent(p))
                            .font(Theme.ui(.caption)).foregroundColor(Theme.changeColor(u))
                    }
                }
            }
            HStack(spacing: 10) {
                detail("Qty", pfQuantity(h.quantity))
                detail("Avg cost", pfMoney(h.avgCost, h.quoteCurrency))
                detail("Last", h.last.map { pfMoney($0, h.quoteCurrency) } ?? "—")
                detail("Weight", formatPercent(h.weight))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func detail(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
            Text(verbatim: value).font(Theme.ui(.caption)).foregroundColor(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
