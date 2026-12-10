import SwiftUI
import UniformTypeIdentifiers

/// Файл CSV, открытый через «Открыть в…» / Файлы: ContentView кладёт сюда копию, вкладка «Портфель» открывает импорт.
@MainActor
final class PfImportRouter: ObservableObject {
    static let shared = PfImportRouter()
    @Published var pendingURL: URL?

    /// Копирует файл в папку временных (доступ к исходному может закончиться) и ставит в очередь.
    func open(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("import-" + UUID().uuidString + "-" + url.lastPathComponent)
        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { pendingURL = dest }
    }
}

/// Импорт сделок из CSV: выбор файла → определение формата → предпросмотр «что будет импортировано» → импорт.
struct PfImportView: View {
    /// Файл, уже выбранный пользователем (Открыть в…); nil — сразу показать выбор файла.
    var url: URL?
    var onDone: (Int) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = MyPortfolioStore.shared
    @ObservedObject private var market = PfMarketData.shared
    @EnvironmentObject private var indexStore: IndexStore

    @State private var showPicker = false
    @State private var fileName = ""
    @State private var table: PfTable?
    @State private var brokerId = ""                       // id разборщика или "generic"
    @State private var mapping = PfColumnMapping()
    @State private var targetId: UUID?
    @State private var fallbackCurrency = "EUR"
    @State private var manual: [String: PfResolved] = [:]
    @State private var excluded: Set<String> = []
    @State private var pickingFor: String?
    @State private var errorText: String?
    @State private var learned: [String: String] = [:]

    private static let currencies = ["USD", "EUR", "GBP", "CHF", "JPY", "CAD", "AUD", "SEK", "NOK", "DKK", "PLN", "HKD", "CNY", "MXN", "BRL"]

    // MARK: вычисляемое

    private var target: MyPortfolio? { store.portfolios.first { $0.id == targetId } ?? store.selected }

    private var draft: PfImportDraft? {
        guard let table else { return nil }
        if brokerId == PfGenericParser.id { return mapping.isUsable ? PfGenericParser.parse(table, mapping: mapping) : nil }
        return PfImporters.parser(id: brokerId)?.parse(table)
    }

    private var planned: [PfPlannedRow] { draft.map(plan) ?? [] }

    private func plan(_ draft: PfImportDraft) -> [PfPlannedRow] {
        PfImportPlanner.plan(draft: draft, existing: target?.transactions ?? [], catalog: market.catalog,
                                    learned: learned, fallbackCurrency: fallbackCurrency, manual: manual)
    }

    var body: some View {
        NavigationStack {
            Group {
                if table == nil { start } else { preview }
            }
            .scrollContentBackground(.hidden)
            .themeScreen()
            .navigationTitle(Text(p12: "Import transactions"))
            .navigationBarTitleDisplayMode(.inline)
            .themeNavBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.commaSeparatedText, .plainText, .text, .data]) { result in
                if case .success(let u) = result { load(u) }
            }
            .sheet(item: Binding(get: { pickingFor.map { PickTarget(id: $0) } }, set: { pickingFor = $0?.id })) { target in
                TickerSearchView { entry in pick(entry, for: target.id) }
            }
        }
        .tint(Theme.gold)
        .task {
            learned = PfLearnedTickers.load()
            fallbackCurrency = target?.baseCurrency.rawValue ?? "EUR"
            targetId = store.selected?.id
            await market.loadCatalog(indices: indexStore.indices)
            #if DEBUG
            if table == nil, url == nil, UserDefaults.standard.string(forKey: "openScreen") == "import" { loadText(Self.debugSample, name: "trade_republic.csv") }
            #endif
            if table == nil, let url { load(url) }
        }
    }

    private struct PickTarget: Identifiable { let id: String }

    // MARK: шаг 1: выбор файла

    private var start: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text.magnifyingglass").font(.system(size: 44)).foregroundColor(Theme.gold)
            Text(p12: "Import from your broker").font(Theme.serif(.title2)).foregroundColor(Theme.text)
            Text(p12: "Choose a CSV export. Supported: Interactive Brokers, Trade Republic, DEGIRO, eToro, Revolut, XTB, Schwab, Fidelity, Robinhood, Yahoo Finance, or any CSV with column mapping.")
                .font(Theme.ui(.subheadline)).foregroundColor(Theme.muted).multilineTextAlignment(.center)
            Button { showPicker = true } label: { Label { Text(p12: "Choose file") } icon: { Image(systemName: "folder") } }
                .buttonStyle(OutlinedButtonStyle())
                .accessibilityIdentifier("chooseFile")
            if let errorText { Text(verbatim: errorText).font(Theme.ui(.caption)).foregroundColor(Theme.danger) }
        }
        .padding(32)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: шаг 2: предпросмотр

    private var preview: some View {
        let d = draft
        let rows = d.map(plan) ?? []
        let ready = rows.filter { $0.status == .ready && !excluded.contains($0.id) }
        let dup = rows.filter { $0.status == .duplicate }.count
        let need = rows.filter { $0.status == .needsTicker }.count
        let bad = rows.filter { if case .invalid = $0.status { return true } else { return false } }.count
        return List {
            Section {
                LabeledContent { Text(verbatim: fileName).foregroundColor(Theme.muted).lineLimit(1) } label: { Text(p12: "File") }
                    .listRowBackground(Theme.panel)
                Picker(selection: $brokerId) {
                    ForEach(PfImporters.choices) { Text(verbatim: $0.title).tag($0.id) }
                    Text(p12: "Other format (map columns)").tag(PfGenericParser.id)
                } label: { Text(p12: "Format") }
                    .listRowBackground(Theme.panel)
                    .accessibilityIdentifier("importFormat")
                if store.portfolios.count > 1 {
                    Picker(selection: Binding(get: { target?.id ?? UUID() }, set: { targetId = $0 })) {
                        ForEach(store.portfolios) { Text(verbatim: $0.name).tag($0.id) }
                    } label: { Text(p12: "Into portfolio") }
                        .listRowBackground(Theme.panel)
                } else if store.portfolios.isEmpty {
                    Text(p12: "A new portfolio will be created.").foregroundColor(Theme.muted).listRowBackground(Theme.panel)
                }
                Picker(selection: $fallbackCurrency) {
                    ForEach(Self.currencies, id: \.self) { Text(verbatim: $0).tag($0) }
                } label: { Text(p12: "Currency when the file has none") }
                    .listRowBackground(Theme.panel)
            }
            if brokerId == PfGenericParser.id { mappingSection }
            if d == nil {
                Section { Text(p12: "Choose at least the date, ticker (or name), quantity and price columns.").foregroundColor(Theme.muted)
                    .listRowBackground(Theme.panel) }
            } else {
                Section {
                    summaryRow("Ready to import", ready.count, color: Theme.ok)
                    if dup > 0 { summaryRow("Already in the portfolio", dup, color: Theme.muted) }
                    if need > 0 { summaryRow("Need a ticker", need, color: Theme.gold) }
                    if bad + (d?.skipped.count ?? 0) > 0 { summaryRow("Skipped lines", bad + (d?.skipped.count ?? 0), color: Theme.muted) }
                }
                Section {
                    ForEach(rows.prefix(400)) { r in rowView(r) }
                    if rows.count > 400 {
                        Text(verbatim: p12f("…and %lld more", rows.count - 400)).foregroundColor(Theme.muted).listRowBackground(Theme.panel)
                    }
                } header: { Text(p12: "Preview") }
            }
            Section {
                Button { doImport(ready) } label: {
                    HStack {
                        Spacer()
                        Text(verbatim: p12f("Import %lld transactions", ready.count)).font(Theme.ui(.headline))
                        Spacer()
                    }
                }
                .disabled(ready.isEmpty)
                .accessibilityIdentifier("doImport")
            }
            .listRowBackground(Theme.panel)
        }
        .onChange(of: brokerId) { _, _ in manual = [:]; excluded = [] }
    }

    private func summaryRow(_ title: String, _ n: Int, color: Color) -> some View {
        HStack {
            Text(p12: LocalizedStringKey(title))
            Spacer()
            Text(verbatim: "\(n)").foregroundColor(color).font(Theme.ui(.subheadline, weight: .semibold))
        }
        .font(Theme.ui(.subheadline))
        .listRowBackground(Theme.panel)
    }

    private func rowView(_ r: PfPlannedRow) -> some View {
        let included = r.status == .ready && !excluded.contains(r.id)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pfTypeLabel(r.row.type))
                        .font(Theme.ui(.caption, weight: .semibold))
                        .foregroundColor(r.row.type == .sell ? Theme.danger : (r.row.type == .buy ? Theme.ok : Theme.gold))
                    if let t = r.resolved?.ticker {
                        Text(verbatim: t).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                    } else {
                        Button { pickingFor = r.id } label: {
                            Text(verbatim: (r.row.name.isEmpty ? (r.row.symbol.isEmpty ? r.row.isin : r.row.symbol) : r.row.name))
                                .font(Theme.ui(.subheadline)).foregroundColor(Theme.gold).lineLimit(1)
                            Image(systemName: "magnifyingglass").font(.caption).foregroundColor(Theme.gold)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text(verbatim: displayDay(r.row.day) + " · " + pfQuantity(r.row.quantity) + " × " + pfMoney(r.row.price, r.currency)
                     + (r.row.tax > 0 ? " · " + p12f("tax %@", pfMoney(r.row.tax, r.currency)) : ""))
                    .font(Theme.ui(.caption)).foregroundColor(Theme.muted).lineLimit(2)
                if r.resolved?.verified == false {
                    Text(p12: "Ticker not in our lists: prices may be missing.").font(Theme.ui(.caption2)).foregroundColor(Theme.gold)
                }
            }
            Spacer(minLength: 4)
            switch r.status {
            case .ready:
                Button { if included { excluded.insert(r.id) } else { excluded.remove(r.id) } } label: {
                    Image(systemName: included ? "checkmark.circle.fill" : "circle").foregroundColor(included ? Theme.gold : Theme.muted)
                }
                .buttonStyle(.plain)
            case .duplicate:
                Text(p12: "Duplicate").font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
            case .needsTicker:
                Text(p12: "Choose ticker").font(Theme.ui(.caption2)).foregroundColor(Theme.gold)
            case .invalid:
                Text(p12: "Unreadable").font(Theme.ui(.caption2)).foregroundColor(Theme.danger)
            }
        }
        .opacity(r.status == .duplicate ? 0.5 : 1)
        .listRowBackground(Theme.panel)
    }

    // MARK: сопоставление колонок вручную

    private var headerNames: [String] {
        guard let first = table?.rows.first else { return [] }
        return mapping.hasHeader ? first : first.indices.map { p12f("Column %lld", $0 + 1) }
    }

    private var mappingSection: some View {
        Section {
            Toggle(isOn: $mapping.hasHeader) { Text(p12: "First row is a header") }.listRowBackground(Theme.panel)
            mapPicker("Date", \.date)
            mapPicker("Type (buy / sell / dividend)", \.type)
            mapPicker("Ticker", \.symbol)
            mapPicker("ISIN", \.isin)
            mapPicker("Name", \.name)
            mapPicker("Quantity", \.quantity)
            mapPicker("Price", \.price)
            mapPicker("Total amount", \.amount)
            mapPicker("Currency", \.currency)
            mapPicker("Fee", \.fee)
            mapPicker("Tax withheld", \.tax)
            Picker(selection: $mapping.dateOrder) {
                Text(p12: "Detect automatically").tag(PfDateOrder.auto)
                Text(p12: "Day / month / year").tag(PfDateOrder.dayFirst)
                Text(p12: "Month / day / year").tag(PfDateOrder.monthFirst)
            } label: { Text(p12: "Date format") }
                .listRowBackground(Theme.panel)
        } header: { Text(p12: "Columns") }
    }

    private func mapPicker(_ title: String, _ key: WritableKeyPath<PfColumnMapping, Int?>) -> some View {
        Picker(selection: Binding(get: { mapping[keyPath: key] ?? -1 }, set: { mapping[keyPath: key] = $0 < 0 ? nil : $0 })) {
            Text("—").tag(-1)
            ForEach(Array(headerNames.enumerated()), id: \.offset) { i, name in Text(verbatim: name.isEmpty ? "#\(i + 1)" : name).tag(i) }
        } label: { Text(p12: LocalizedStringKey(title)) }
            .listRowBackground(Theme.panel)
    }

    // MARK: действия

    private func displayDay(_ day: String) -> String {
        (PfDay.date(day) ?? Date()).formatted(.dateTime.day().month(.abbreviated).year().locale(AppLanguage.locale))
    }

    private func load(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { errorText = AppLanguage.string("Could not read the file."); return }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .isoLatin1)
        guard let text else { errorText = AppLanguage.string("Could not read the file."); return }
        loadText(text, name: url.lastPathComponent)
    }

    private func loadText(_ text: String, name: String) {
        let t = PfTable(text: text)
        guard !t.rows.isEmpty else { errorText = AppLanguage.string("Could not read the file."); return }
        table = t
        fileName = name
        manual = [:]; excluded = []
        if let p = PfImporters.detect(t) {
            brokerId = p.id
        } else {
            brokerId = PfGenericParser.id
        }
        mapping = PfColumnMapping.guess(headerRow: t.rows[0])
        // Для форматов с известной валютой по умолчанию — её, иначе валюта портфеля.
        if let p = PfImporters.detect(t), let c = p.parse(t).defaultCurrency { fallbackCurrency = c }
    }

    private func pick(_ entry: PfCatalogEntry, for rowId: String) {
        let resolved = PfResolved(ticker: entry.t, indexId: entry.i, name: entry.n, verified: !entry.i.isEmpty)
        // Тот же ISIN, тикер или название в других строках получают тот же выбор.
        guard let source = planned.first(where: { $0.id == rowId })?.row else { return }
        var remember: [String: String] = [:]
        for r in planned where r.resolved == nil {
            let same = (!source.isin.isEmpty && r.row.isin == source.isin) || (!source.symbol.isEmpty && r.row.symbol == source.symbol)
                || (!source.name.isEmpty && r.row.name == source.name) || r.id == rowId
            if same { manual[r.id] = resolved }
        }
        if !source.isin.isEmpty { remember[source.isin] = entry.t }
        if !source.symbol.isEmpty { remember[source.symbol.uppercased()] = entry.t }
        learned.merge(remember) { _, new in new }
        PfLearnedTickers.remember(remember)
    }

    private func doImport(_ rows: [PfPlannedRow]) {
        let txns = rows.compactMap(\.transaction)
        guard !txns.isEmpty else { return }
        var pid = target?.id
        if pid == nil {
            pid = store.create(name: AppLanguage.string("My portfolio"), base: PfBase(rawValue: fallbackCurrency) ?? .EUR).id
        }
        if let pid { store.add(txns, to: pid); store.selectedId = pid; store.showAll = false }
        onDone(txns.count)
        dismiss()
    }

    #if DEBUG
    /// Для снимков экрана: `-openScreen import` сразу показывает предпросмотр выдуманной выгрузки Trade Republic.
    static let debugSample = """
    datetime,date,account_type,category,type,asset_class,name,symbol,shares,price,amount,fee,tax,currency,original_amount,original_currency,fx_rate,description,transaction_id,counterparty_name,counterparty_iban,payment_reference,mcc_code
    2024-03-04T09:10:11.000Z,2024-03-04,DEFAULT,TRADING,BUY,STOCK,Apple,US0378331005,2.5,175.2,-438,-1,0,EUR,,,,Apple Buy,tr-0001,,,,
    2024-03-12T09:10:11.000Z,2024-03-12,DEFAULT,TRADING,BUY,STOCK,Microsoft,US5949181045,3,402.1,-1206.3,-1,0,EUR,,,,Microsoft Buy,tr-0002,,,,
    2024-04-08T11:00:00.000Z,2024-04-08,DEFAULT,TRADING,SELL,STOCK,Apple,US0378331005,-1,180,180,-1,-0.5,EUR,,,,Apple Sell,tr-0003,,,,
    2024-05-15T06:00:00.000Z,2024-05-15,DEFAULT,CASH,DIVIDEND,STOCK,Apple,US0378331005,1.5,0.2,0.26,0,-0.04,EUR,,,,Dividend,tr-0004,,,,
    2024-05-20T06:00:00.000Z,2024-05-20,DEFAULT,TRADING,BUY,FUND,iShares Core MSCI World,IE00B4L5Y983,10,98.5,-985,-1,0,EUR,,,,ETF Buy,tr-0005,,,,
    2024-05-22T06:00:00.000Z,2024-05-22,DEFAULT,CASH,CARD_TRANSACTION,,Coffee,,,,-3.5,0,0,EUR,,,,Card,tr-0006,,,,
    """
    #endif
}
