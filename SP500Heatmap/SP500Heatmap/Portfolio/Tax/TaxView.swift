import SwiftUI

/// Экран «Налоги» портфеля (или всех портфелей вместе).
struct TaxView: View {
    let portfolios: [MyPortfolio]
    let title: String
    let base: PfBase

    @ObservedObject private var prefs = TaxPrefs.shared
    @ObservedObject private var market = PfMarketData.shared
    @ObservedObject private var store = MyPortfolioStore.shared
    @EnvironmentObject private var indexStore: IndexStore

    private var report: TaxReport {
        let code = prefs.resolved
        return TaxReportBuilder.build(
            name: title, portfolios: portfolios, all: store.portfolios, code: code,
            year: prefs.yearChoice == 0 ? nil : prefs.yearChoice, settings: prefs.settings(for: code),
            brokerAbroad: prefs.brokerAbroad, base: base, fx: market.fx, quotes: market.quotes, meta: market.meta,
            price: { ticker, day in
                let cur = market.meta[ticker]?.quoteCurrency ?? market.quotes[ticker]?.currency ?? "USD"
                if let closes = market.closes(ticker), let c = closes.last(where: { $0.date <= day }) ?? closes.first { return (c.close, cur) }
                if let q = market.quotes[ticker] { return (q.last, cur) }
                return nil
            })
    }

    var body: some View {
        let r = report
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 12) {
                header(r).id("head")
                if let b = r.box3 { box3Card(r, b).id("gains") } else { gainsCard(r).id("gains") }
                if r.country != nil { dividendsCard(r).id("div") }
                if !r.flags.isEmpty { flagsCard(r).id("flags") }
                if r.box3 == nil { salesCard(r).id("sales") }
                if !r.sellNow.isEmpty { sellNowCard(r).id("sell") }
                if !r.lines.isEmpty { reportsCard(r).id("reports") }
                deadlineCard(r).id("deadline")
                warningsCard(r).id("warn")
                footerCard(r)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        #if DEBUG
        .task {
            // `-taxScroll sales|sell|reports|warn…` — для снимков экрана.
            if let id = UserDefaults.standard.string(forKey: "taxScroll") {
                for _ in 0..<3 {
                    try? await Task.sleep(for: .seconds(4))
                    proxy.scrollTo(id, anchor: .top)
                }
            }
        }
        #endif
        }
        .themeScreen()
        .navigationTitle(Text(tax: "tax.title"))
        .navigationBarTitleDisplayMode(.inline)
        .themeNavBar()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: TaxExportFile(name: "\(title)-\(r.yearLabel.replacingOccurrences(of: "/", with: "-"))-tax", data: Data(TaxExport.csv(r).utf8), ext: "csv"),
                              preview: SharePreview("\(title) \(r.yearLabel).csv")) {
                        Label(tx("tax.export.csv"), systemImage: "tablecells")
                    }
                    ShareLink(item: TaxExportFile(name: "\(title)-\(r.yearLabel.replacingOccurrences(of: "/", with: "-"))-tax", data: TaxExport.pdf(r), ext: "pdf"),
                              preview: SharePreview("\(title) \(r.yearLabel).pdf")) {
                        Label(tx("tax.export.pdf"), systemImage: "doc.richtext")
                    }
                } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel(Text(tax: "tax.export"))
                    .accessibilityIdentifier("taxExport")
            }
        }
        .task { await market.refresh(MyPortfolio(name: "tax", baseCurrency: base, transactions: portfolios.flatMap(\.transactions)), indices: indexStore.indices) }
    }

    // MARK: карточки

    private func money(_ v: Double, _ r: TaxReport, signed: Bool = false) -> String { pfMoney(v, r.currency, signed: signed) }

    private func row(_ label: String, _ value: String, color: Color = Theme.text, bold: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: label).font(Theme.ui(.subheadline)).foregroundColor(Theme.muted)
            Spacer(minLength: 12)
            Text(verbatim: value).font(Theme.ui(.subheadline, weight: bold ? .semibold : .regular)).foregroundColor(color)
                .multilineTextAlignment(.trailing)
        }
    }

    private func card<Content: View>(_ titleKey: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tax: LocalizedStringKey(titleKey)).font(Theme.ui(.headline)).foregroundColor(Theme.text)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .panelCard()
    }

    private func header(_ r: TaxReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    Picker(selection: $prefs.country) {
                        Text(tax: "tax.country.auto").tag(TaxPrefs.auto)
                        ForEach(TaxRules.order, id: \.self) { Text(verbatim: pfCountryName($0)).tag($0) }
                        Text(tax: "tax.country.other").tag(TaxRules.other)
                    } label: { EmptyView() }
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: taxCountryName(r.code)).font(Theme.ui(.title3, weight: .semibold))
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .foregroundColor(Theme.gold)
                }
                .accessibilityIdentifier("taxCountryMenu")
                Spacer()
                Menu {
                    Picker(selection: Binding(get: { r.year }, set: { prefs.yearChoice = $0 })) {
                        ForEach(r.years, id: \.self) { Text(verbatim: TaxYear.label($0, start: r.country?.year ?? [1, 1])).tag($0) }
                    } label: { EmptyView() }
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: r.yearLabel).font(Theme.ui(.title3, weight: .semibold))
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .foregroundColor(Theme.gold)
                }
            }
            Text(verbatim: txf("tax.period", r.yearLabel, taxDate(r.from), taxDate(r.to)))
                .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
            NavigationLink { TaxSettingsView() } label: {
                HStack {
                    Image(systemName: "slider.horizontal.3")
                    Text(tax: "tax.settings")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .font(Theme.ui(.subheadline)).foregroundColor(Theme.gold)
            }
            if let c = r.country {
                Text(verbatim: txf(["tax.conf.high", "tax.conf.medium", "tax.conf.low"][c.confidenceLevel]))
                    .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
            }
            if r.missingFX { Text(tax: "tax.missingFX").font(Theme.ui(.caption)).foregroundColor(Theme.gold) }
            if r.oversold { Text(tax: "tax.oversold").font(Theme.ui(.caption)).foregroundColor(Theme.gold) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .panelCard()
    }

    private func gainsCard(_ r: TaxReport) -> some View {
        let x = r.result
        return card("tax.realized.title") {
            row(tx("tax.realized"), money(x.net, r, signed: true), color: Theme.changeColor(x.net), bold: true)
            row(tx("tax.gainsTotal"), money(x.gains, r))
            row(tx("tax.lossesTotal"), money(-x.losses, r))
            if let st = x.shortTerm, let lt = x.longTerm {
                row(tx("tax.shortTerm"), money(st, r, signed: true))
                row(tx("tax.longTerm"), money(lt, r, signed: true))
            }
            if r.country != nil {
                Divider().overlay(Theme.line)
                if x.allowanceUsed > 0 { row(tx("tax.allowanceUsed"), money(x.allowanceUsed, r)) }
                row(tx("tax.taxableGains"), money(x.taxableGains, r))
                row(tx("tax.estTax"), money(x.gainsTax, r), bold: true)
                if x.carryLoss > 0 { row(tx("tax.carry"), money(x.carryLoss, r)) }
                if r.flaggedLoss > 0 { row(tx("tax.flaggedLoss"), money(r.flaggedLoss, r), color: Theme.gold) }
                ForEach(x.notes) { n in
                    Text(verbatim: noteText(n, r)).font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                }
            }
        }
    }

    private func noteText(_ n: TaxNote, _ r: TaxReport) -> String {
        let args: [CVarArg] = n.money.map { pfMoney($0, r.currency) } + n.ints.map { $0 as CVarArg }
        return String(format: tx(n.key), locale: AppLanguage.locale, arguments: args)
    }

    private func dividendsCard(_ r: TaxReport) -> some View {
        let x = r.result
        return card("tax.dividends") {
            row(tx("tax.divGross"), money(x.divGross, r))
            row(tx("tax.divWithheld"), money(x.divWithheld, r))
            if r.country != nil, r.box3 == nil {
                row(tx("tax.divTax"), money(x.divTax, r))
                row(tx("tax.credit"), money(x.credit, r))
                row(tx("tax.divDue"), money(x.divDue, r), bold: true)
                if x.excessWithheld > 0.005 { row(tx("tax.excess"), money(x.excessWithheld, r)) }
                Divider().overlay(Theme.line)
                row(tx("tax.totalTax"), money(x.totalTax, r), bold: true)
            }
        }
    }

    private func box3Card(_ r: TaxReport, _ b: TaxEngine.Box3Result) -> some View {
        card("tax.box3") {
            row(txf("tax.box3.value", String(r.year)), money(b.value, r))
            row(tx("tax.box3.return"), money(b.deemedReturn, r))
            row(tx("tax.box3.tax"), money(b.tax, r), bold: true)
            if b.missing > 0 { Text(verbatim: txf("tax.box3.missing", b.missing)).font(Theme.ui(.caption)).foregroundColor(Theme.gold) }
            Text(tax: "tax.box3.note").font(Theme.ui(.caption)).foregroundColor(Theme.muted)
        }
    }

    private func flagsCard(_ r: TaxReport) -> some View {
        card("tax.flags") {
            ForEach(r.flags) { f in
                if let d = r.disposals.first(where: { $0.id == f.disposalId }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(d.ticker) · \(taxDate(d.sellDay)) · \(money(d.gain, r, signed: true))")
                            .font(Theme.ui(.subheadline, weight: .medium)).foregroundColor(Theme.text)
                        Text(verbatim: txf(f.kind == .gbMatch ? "tax.flag.gb" : "tax.flag.wash", taxDate(f.otherDay)))
                            .font(Theme.ui(.caption)).foregroundColor(Theme.gold)
                    }
                }
            }
        }
    }

    private func salesCard(_ r: TaxReport) -> some View {
        card("tax.sales") {
            if r.disposals.isEmpty {
                Text(tax: "tax.noSales").font(Theme.ui(.subheadline)).foregroundColor(Theme.muted)
            }
            ForEach(r.disposals) { d in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(verbatim: d.ticker).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                        Text(verbatim: taxDate(d.sellDay)).font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                        Spacer()
                        Text(verbatim: money(d.gain, r, signed: true)).font(Theme.ui(.subheadline, weight: .medium))
                            .foregroundColor(Theme.changeColor(d.gain))
                    }
                    Text(verbatim: "\(pfQuantity(d.quantity)) · \(tx("tax.proceeds")) \(money(d.proceeds, r)) · \(tx("tax.cost")) \(money(d.cost, r))")
                        .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                    let extra = saleExtra(d)
                    if !extra.isEmpty { Text(verbatim: extra).font(Theme.ui(.caption2)).foregroundColor(Theme.muted) }
                }
            }
        }
    }

    private func saleExtra(_ d: TaxDisposal) -> String {
        var parts: [String] = []
        if let b = d.buyDay { parts.append("\(tx("tax.bought")) \(taxDate(b))") }
        if let h = d.holdingDays { parts.append(txf("tax.held", h)) }
        switch d.rule {
        case .sameDay: parts.append(tx("tax.rule.sameDay"))
        case .thirtyDay: parts.append(tx("tax.rule.thirtyDay"))
        case .pool: parts.append(tx("tax.rule.pool"))
        case .lot: break
        }
        return parts.joined(separator: " · ")
    }

    private func sellNowCard(_ r: TaxReport) -> some View {
        card("tax.sellNow") {
            Text(verbatim: txf("tax.sellNow.sub", r.sellNowYearLabel)).font(Theme.ui(.caption)).foregroundColor(Theme.muted)
            ForEach(r.sellNow) { s in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(verbatim: s.ticker).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                        Spacer()
                        Text(verbatim: money(s.tax, r)).font(Theme.ui(.subheadline, weight: .medium)).foregroundColor(Theme.text)
                    }
                    Text(verbatim: "\(tx("tax.value")) \(money(s.value, r)) · \(tx("tax.gain")) \(money(s.gain, r, signed: true))")
                        .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                }
            }
        }
    }

    private func reportsCard(_ r: TaxReport) -> some View {
        card("tax.reports") {
            if !prefs.brokerAbroad {
                Text(tax: "tax.rep.na").font(Theme.ui(.subheadline)).foregroundColor(Theme.muted)
            }
            ForEach(r.lines) { l in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: l.rule.name).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                        Spacer()
                        Text(verbatim: statusText(l.status)).font(Theme.ui(.caption, weight: .semibold))
                            .foregroundColor(l.status == .required ? Theme.gold : Theme.muted)
                    }
                    if let thr = l.rule.thr, let cur = l.rule.cur {
                        let valueKey = l.rule.basis == "cost" ? "tax.rep.valueCost" : "tax.rep.value"
                        Text(verbatim: txf("tax.rep.threshold", pfMoney(thr, cur)) + (l.value.flatMap { $0 > 0 ? " · " + txf(valueKey, pfMoney($0, cur)) : nil } ?? ""))
                            .font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                        if l.rule.any_time == true { Text(tax: "tax.rep.anyTime").font(Theme.ui(.caption2)).foregroundColor(Theme.muted) }
                    }
                    Text(verbatim: deadlineText(l.rule, year: r.year)).font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                }
            }
            Text(tax: "tax.rep.scope").font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
            if let i = r.ivafe, let c = r.country {
                row(tx("tax.ivafe"), pfMoney(i, c.cur))
            }
        }
    }

    private func statusText(_ s: TaxEngine.ReportStatus) -> String {
        switch s {
        case .required: return tx("tax.rep.required")
        case .below: return tx("tax.rep.below")
        case .info: return tx("tax.rep.info")
        }
    }

    private func deadlineText(_ rule: TaxReportRule, year: Int) -> String {
        var s: String
        let to = taxDate(rule.to.day(forYear: year))
        if let f = rule.from { s = txf("tax.rep.window", taxDate(f.day(forYear: year)), to) }
        else { s = txf(rule.approx == true ? "tax.deadline.approx" : "tax.rep.due", to) }
        if let e = rule.ext { s += " · " + txf("tax.deadline.ext", taxDate(e.day(forYear: year))) }
        return s
    }

    private func deadlineCard(_ r: TaxReport) -> some View {
        card("tax.deadlines") {
            if let d = r.filingDay {
                Text(verbatim: txf(r.filingApprox ? "tax.deadline.approx" : "tax.deadline.filing", taxDate(d)))
                    .font(Theme.ui(.subheadline)).foregroundColor(Theme.text)
                if let e = r.extensionDay {
                    Text(verbatim: txf("tax.deadline.ext", taxDate(e))).font(Theme.ui(.caption)).foregroundColor(Theme.muted)
                }
            } else {
                Text(tax: "tax.deadline.none").font(Theme.ui(.subheadline)).foregroundColor(Theme.muted)
            }
        }
    }

    private func warningsCard(_ r: TaxReport) -> some View {
        card("tax.special") {
            ForEach(r.warnings, id: \.self) { w in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.caption).foregroundColor(Theme.gold).padding(.top, 2)
                    Text(verbatim: tx("warn." + w)).font(Theme.ui(.caption)).foregroundColor(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func footerCard(_ r: TaxReport) -> some View {
        Text(tax: "tax.disclaimer")
            .font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
    }
}

#if DEBUG
/// `-openScreen tax`: экран «Налоги» для всех портфелей (или выбранного) — для проверки на симуляторе.
struct DebugTaxScreen: View {
    @ObservedObject private var store = MyPortfolioStore.shared
    var body: some View {
        if store.isCombined || store.selected == nil {
            TaxView(portfolios: store.portfolios, title: "All", base: store.portfolios.first?.baseCurrency ?? .EUR)
        } else if let p = store.selected {
            TaxView(portfolios: [p], title: p.name, base: p.baseCurrency)
        }
    }
}
#endif
