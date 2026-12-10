import SwiftUI

// Экраны версии 1.2: разбивка «все портфели вместе», управление портфелями, карточка позиции, правка количества.

// MARK: Все портфели вместе: разбивка

struct PfByPortfolioCard: View {
    struct Part: Identifiable {
        var portfolio: MyPortfolio
        var result: PfResult
        var id: UUID { portfolio.id }
    }
    let parts: [Part]
    let base: PfBase
    let total: Double
    var onSelect: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(p12: "By portfolio").font(Theme.ui(.headline)).foregroundColor(Theme.text).padding(14)
            ForEach(parts) { part in
                Divider().overlay(Theme.line)
                Button { onSelect(part.id) } label: { row(part) }.buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCard()
        .accessibilityIdentifier("byPortfolio")
    }

    private func row(_ part: Part) -> some View {
        let s = part.result.summary
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: part.portfolio.name).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text).lineLimit(1)
                Text(verbatim: part.portfolio.baseCurrency.rawValue + " · " + formatPercent(total > 0 ? s.value / total * 100 : 0))
                    .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: pfMoney(s.value, base.rawValue)).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                Text(verbatim: pfMoney(s.totalPL, base.rawValue, signed: true))
                    .font(Theme.ui(.caption)).foregroundColor(Theme.changeColor(s.totalPL))
            }
            Image(systemName: "chevron.right").font(.caption).foregroundColor(Theme.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

// MARK: Управление портфелями

struct PfManagePortfoliosView: View {
    @ObservedObject private var store = MyPortfolioStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: MyPortfolio?
    @State private var renameText = ""
    @State private var creating = false
    @State private var newName = ""
    @State private var newBase: PfBase = .EUR
    @State private var deleting: MyPortfolio?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.portfolios) { p in
                        row(p)
                    }
                    .onMove { store.move(from: $0, to: $1) }
                    .onDelete { offsets in deleting = offsets.map { store.portfolios[$0] }.first }
                } footer: {
                    Text(p12: "Drag to reorder. Each portfolio has its own base currency.")
                }
                Section {
                    Button { newName = ""; creating = true } label: { Label("New portfolio", systemImage: "plus") }
                        .accessibilityIdentifier("managerNew")
                }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .themeScreen()
            .navigationTitle(Text(p12: "Manage portfolios"))
            .navigationBarTitleDisplayMode(.inline)
            .themeNavBar()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Rename portfolio", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Portfolio name", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") { if let p = renaming { store.rename(p.id, to: renameText) } }
            }
            .alert("New portfolio", isPresented: $creating) {
                TextField("Portfolio name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.create(name: n.isEmpty ? AppLanguage.string("My portfolio") : n, base: newBase)
                }
            }
            .confirmationDialog("Delete this portfolio?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete portfolio", role: .destructive) { if let p = deleting { store.delete(p.id) } }
            }
        }
        .tint(Theme.gold)
    }

    private func row(_ p: MyPortfolio) -> some View {
        HStack {
            Button { renameText = p.name; renaming = p } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: p.name).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                    Text(verbatim: p12f("%lld transactions", p.transactions.count)).font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Menu {
                Picker(selection: Binding(get: { p.baseCurrency }, set: { store.setBase(p.id, $0) })) {
                    ForEach(PfBase.allCases) { Text(verbatim: $0.rawValue).tag($0) }
                } label: { Text("Base currency") }
            } label: {
                Text(verbatim: p.baseCurrency.rawValue).themeChip(selected: false)
            }
        }
        .listRowBackground(Theme.panel)
    }
}

// MARK: Карточка позиции

struct PfPositionView: View {
    let portfolioId: UUID
    let ticker: String
    @ObservedObject private var store = MyPortfolioStore.shared
    @ObservedObject private var market = PfMarketData.shared
    @EnvironmentObject private var indexStore: IndexStore
    @State private var editing: MyPortfolio.Transaction?
    @State private var adding = false
    @State private var adjusting = false
    @State private var companyRef: CompanyRef?

    private var portfolio: MyPortfolio? { store.portfolios.first { $0.id == portfolioId } }

    var body: some View {
        Group {
            if let p = portfolio { content(p) } else { Text("No data yet.").foregroundColor(Theme.muted) }
        }
        .themeScreen()
        .navigationTitle(Text(verbatim: ticker))
        .navigationBarTitleDisplayMode(.inline)
        .themeNavBar()
        .companyDestination($companyRef)
    }

    private func content(_ p: MyPortfolio) -> some View {
        let txns = p.transactions.filter { $0.ticker == ticker }
        let result = PfCalc.compute(transactions: txns, base: p.baseCurrency, fx: market.fx, quotes: market.quotes,
                                    meta: market.meta, method: PfLotMethod.display)
        let ledger = PfLedger.build(transactions: txns, method: .fifo, base: p.baseCurrency, fx: market.fx,
                                    quoteCurrency: { market.meta[$0]?.quoteCurrency ?? market.quotes[$0]?.currency })
        let h = result.holdings.first
        let code = p.baseCurrency.rawValue
        return List {
            Section {
                if let h {
                    line("Qty", pfQuantity(h.quantity))
                    line("Avg cost", pfMoney(h.avgCost, h.quoteCurrency))
                    line("Last", h.last.map { pfMoney($0, h.quoteCurrency) } ?? "—")
                    line("Market value", h.value.map { pfMoney($0, code) } ?? "—")
                    if let u = h.unrealized, let pc = h.unrealizedPct {
                        line("Unrealized", pfMoney(u, code, signed: true) + " · " + pfSignedPercent(pc), color: Theme.changeColor(u))
                    }
                } else {
                    Text(p12: "This position is closed.").foregroundColor(Theme.muted).listRowBackground(Theme.panel)
                }
                line("Realized", pfMoney(result.summary.realized, code, signed: true), color: Theme.changeColor(result.summary.realized))
                line("Dividends received", pfMoney(result.summary.dividends, code))
                if result.summary.withholding > 0 { line("Dividend tax withheld", pfMoney(result.summary.withholding, code), p12: true) }
            }
            Section {
                Button { adding = true } label: { Label("Add transaction", systemImage: "plus") }
                if let h {
                    Button { adjusting = true } label: {
                        Label { Text(p12: "Adjust quantity") } icon: { Image(systemName: "slider.horizontal.3") }
                    }
                    .accessibilityIdentifier("adjustQuantity")
                    Button {
                        let ref = CompanyRef(ticker: ticker, name: h.name.isEmpty ? ticker : h.name, index: h.indexId.isEmpty ? nil : h.indexId)
                        prepareCompany(ref, store: indexStore)
                        companyRef = ref
                    } label: { Label { Text(p12: "Company page") } icon: { Image(systemName: "building.2") } }
                }
            }
            .listRowBackground(Theme.panel)
            if !ledger.openLots.isEmpty {
                Section {
                    ForEach(ledger.openLots) { lot in
                        HStack {
                            Text(verbatim: displayDay(lot.openDay)).foregroundColor(Theme.text)
                            Spacer()
                            Text(verbatim: pfQuantity(lot.quantity) + " × " + pfMoney(lot.unitCostTxn, lot.currency)).foregroundColor(Theme.muted)
                        }
                        .font(Theme.ui(.subheadline))
                        .listRowBackground(Theme.panel)
                    }
                } header: { Text(p12: "Open lots (FIFO)") }
            }
            if !ledger.gains.isEmpty {
                Section {
                    ForEach(ledger.gains) { g in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: displayDay(g.sellDay)).foregroundColor(Theme.text)
                                Text(verbatim: pfQuantity(g.quantity) + (g.buyDay.map { " · " + displayDay($0) } ?? ""))
                                    .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                            }
                            Spacer()
                            Text(verbatim: pfMoney(g.gainBase, code, signed: true)).foregroundColor(Theme.changeColor(g.gainBase))
                        }
                        .font(Theme.ui(.subheadline))
                        .listRowBackground(Theme.panel)
                    }
                } header: { Text(p12: "Realized by lot (FIFO)") }
            }
            if !ledger.dividends.isEmpty {
                Section {
                    ForEach(ledger.dividends) { d in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: displayDay(d.day)).foregroundColor(Theme.text)
                                if d.withholding > 0 {
                                    Text(verbatim: p12f("Tax withheld %@", pfMoney(d.withholding, d.currency)))
                                        .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                                }
                            }
                            Spacer()
                            Text(verbatim: pfMoney(d.net, d.currency)).foregroundColor(Theme.text)
                        }
                        .font(Theme.ui(.subheadline))
                        .listRowBackground(Theme.panel)
                    }
                } header: { Text(p12: "Dividends") }
            }
            Section {
                ForEach(txns.sorted { $0.date > $1.date }) { t in
                    Button { editing = t } label: {
                        HStack {
                            Text(pfTypeLabel(t.type))
                                .foregroundColor(t.type == .sell ? Theme.danger : (t.type == .buy ? Theme.ok : Theme.gold))
                            Text(verbatim: displayDay(t.day)).foregroundColor(Theme.muted)
                            Spacer()
                            Text(verbatim: pfQuantity(t.quantity) + " × " + pfMoney(t.price, t.currency)).foregroundColor(Theme.text)
                        }
                        .font(Theme.ui(.subheadline))
                    }
                    .listRowBackground(Theme.panel)
                }
            } header: { Text("Transactions") }
        }
        .scrollContentBackground(.hidden)
        .sheet(item: $editing) { t in TransactionEditor(portfolio: p, existing: t) }
        .sheet(isPresented: $adding) { TransactionEditor(portfolio: p, existing: nil, presetTicker: ticker) }
        .sheet(isPresented: $adjusting) {
            if let h { PfAdjustQuantityView(portfolio: p, holding: h) }
        }
    }

    private func displayDay(_ day: String) -> String {
        (PfDay.date(day) ?? Date()).formatted(.dateTime.day().month(.abbreviated).year().locale(AppLanguage.locale))
    }

    private func line(_ title: String, _ value: String, color: Color = Theme.text, p12 usesP12: Bool = false) -> some View {
        HStack {
            Group { if usesP12 { Text(p12: LocalizedStringKey(title)) } else { Text(LocalizedStringKey(title)) } }
                .foregroundColor(Theme.muted)
            Spacer()
            Text(verbatim: value).foregroundColor(color).lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(Theme.ui(.subheadline))
        .listRowBackground(Theme.panel)
    }
}

// MARK: Правка количества без удаления позиции

struct PfAdjustQuantityView: View {
    let portfolio: MyPortfolio
    let holding: PfHolding
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = MyPortfolioStore.shared
    @State private var text = ""

    private var newQuantity: Double? { pfParse(text) }

    private var adjustment: MyPortfolio.Transaction? {
        guard let q = newQuantity else { return nil }
        return PfCalc.adjustmentTransaction(ticker: holding.ticker, indexId: holding.indexId, currentQuantity: holding.quantity,
                                            newQuantity: q, avgCost: holding.avgCost, currency: holding.quoteCurrency, day: PfDay.today)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Qty")
                        Spacer()
                        TextField("0", text: $text).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 160)
                            .accessibilityIdentifier("adjustField")
                    }
                } header: {
                    Text(verbatim: p12f("Now: %@", pfQuantity(holding.quantity)))
                } footer: {
                    if let a = adjustment {
                        Text(verbatim: p12f(a.type == .buy ? "A buy of %@ at the average cost %@ will be added. Nothing else changes."
                                                            : "A sale of %@ at the average cost %@ will be added. Nothing else changes.",
                                            pfQuantity(a.quantity), pfMoney(a.price, a.currency)))
                    } else {
                        Text(p12: "Use this to match the number of shares at your broker. Your history stays untouched.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .themeScreen()
            .navigationTitle(Text(p12: "Adjust quantity"))
            .navigationBarTitleDisplayMode(.inline)
            .themeNavBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let a = adjustment { store.upsert(a, in: portfolio.id) }
                        dismiss()
                    }
                    .disabled(adjustment == nil)
                    .accessibilityIdentifier("adjustSave")
                }
            }
        }
        .tint(Theme.gold)
        .presentationDetents([.medium])
        .onAppear { text = holding.quantity == holding.quantity.rounded() ? String(Int(holding.quantity)) : String(holding.quantity) }
    }
}
