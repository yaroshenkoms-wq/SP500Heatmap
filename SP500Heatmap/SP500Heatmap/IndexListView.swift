import SwiftUI

/// Столбец, по которому сортируется состав индекса.
enum IndexListSort: String, CaseIterable, Identifiable {
    case name, change, cap, pe, dividend
    var id: String { rawValue }

    /// Направление «по умолчанию» при первом нажатии на столбец: имя — по возрастанию, остальное — по убыванию.
    var defaultAscending: Bool { self == .name }
}

struct IndexListRow: Identifiable {
    let company: Company
    let change: Double?
    let pe: Double?
    let dividend: Double?
    var id: String { company.ticker }
}

enum IndexListLogic {
    /// Поиск по тикеру и названию без учёта регистра и диакритики.
    static func filter(_ rows: [IndexListRow], query: String) -> [IndexListRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return rows }
        return rows.filter {
            $0.company.ticker.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || $0.company.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// Строки без значения всегда внизу, в каком бы направлении ни шла сортировка.
    static func sort(_ rows: [IndexListRow], by sort: IndexListSort, ascending: Bool) -> [IndexListRow] {
        func number(_ r: IndexListRow) -> Double? {
            switch sort {
            case .name: return nil
            case .change: return r.change
            case .cap: return r.company.marketCap > 0 ? r.company.marketCap : nil
            case .pe: return r.pe
            case .dividend: return r.dividend
            }
        }
        if sort == .name {
            return rows.sorted {
                let c = $0.company.name.localizedCaseInsensitiveCompare($1.company.name)
                return ascending ? c == .orderedAscending : c == .orderedDescending
            }
        }
        let withValue = rows.filter { number($0) != nil }
            .sorted { ascending ? number($0)! < number($1)! : number($0)! > number($1)! }
        let without = rows.filter { number($0) == nil }
            .sorted { $0.company.ticker < $1.company.ticker }
        return withValue + without
    }
}

/// Состав индекса таблицей: сортировка по %, капитализации, P/E, дивидендам и названию, поиск.
struct IndexListView: View {
    let sectors: [Sector]
    let change: (String) -> Double?
    @ObservedObject var webSocketManager: WebSocketManager
    @ObservedObject private var metrics = MetricStore.shared
    @EnvironmentObject private var indexStore: IndexStore
    @State private var sort: IndexListSort = .cap
    @State private var ascending = false
    @State private var query = ""

    private var rows: [IndexListRow] {
        let index = indexStore.selectedId
        let all = sectors.flatMap { $0.subsectors.flatMap(\.companies) }
        let built = all.map { c in
            IndexListRow(company: c, change: change(c.ticker),
                         pe: metrics.value(.pe, ticker: c.ticker, index: index),
                         dividend: metrics.value(.divYield, ticker: c.ticker, index: index))
        }
        return IndexListLogic.sort(IndexListLogic.filter(built, query: query), by: sort, ascending: ascending)
    }

    private func tap(_ column: IndexListSort) {
        if sort == column { ascending.toggle() } else { sort = column; ascending = column.defaultAscending }
    }

    private func header(_ title: String, _ column: IndexListSort, width: CGFloat? = nil, alignment: Alignment = .trailing) -> some View {
        Button { tap(column) } label: {
            HStack(spacing: 2) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(verbatim: title).lineLimit(1).minimumScaleFactor(0.7)
                if sort == column {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .font(Theme.ui(.caption2, weight: .semibold))
            .foregroundColor(sort == column ? Theme.gold : Theme.muted)
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : nil)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let list = rows
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(Theme.muted)
                TextField(text: $query, prompt: Text("Search", tableName: "Smart12")) { Text("Search", tableName: "Smart12") }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(Theme.ui(.subheadline))
                    .foregroundColor(Theme.text)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Theme.muted) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
            .padding(.horizontal).padding(.vertical, 6)

            HStack(spacing: 6) {
                header(AppLanguage.string("Name", table: "Smart12"), .name, alignment: .leading)
                header("%", .change, width: 58)
                header(AppLanguage.string("Cap", table: "Smart12"), .cap, width: 56)
                header("P/E", .pe, width: 42)
                header(AppLanguage.string("Div", table: "Smart12"), .dividend, width: 44)
            }
            .padding(.horizontal).padding(.bottom, 4)
            Divider().overlay(Theme.line)

            if list.isEmpty {
                Text("No matches", tableName: "Smart12")
                    .font(Theme.ui(.footnote)).foregroundColor(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { row in
                            NavigationLink(destination: CompanyDetailView(company: row.company, webSocketManager: webSocketManager)) {
                                rowView(row)
                            }
                            .buttonStyle(.plain)
                            Divider().overlay(Theme.line)
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private func rowView(_ r: IndexListRow) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: r.company.ticker).font(Theme.ui(.subheadline, weight: .semibold)).foregroundColor(Theme.text)
                Text(verbatim: r.company.name).font(Theme.ui(.caption2)).foregroundColor(Theme.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: r.change.map { formatPercent($0) } ?? "–")
                .font(Theme.ui(.caption, weight: .medium))
                .foregroundColor(r.change.map { Theme.changeColor($0) } ?? Theme.muted)
                .frame(width: 58, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.7)
            Text(verbatim: r.company.marketCap > 0 ? formatCompact(r.company.marketCap) : "–")
                .font(Theme.ui(.caption)).foregroundColor(Theme.text)
                .frame(width: 56, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.7)
            Text(verbatim: r.pe.map { formatDecimal($0, fractionDigits: 1) } ?? "–")
                .font(Theme.ui(.caption)).foregroundColor(Theme.text)
                .frame(width: 42, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.7)
            Text(verbatim: r.dividend.map { formatPercent($0) } ?? "–")
                .font(Theme.ui(.caption)).foregroundColor(Theme.text)
                .frame(width: 44, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal).padding(.vertical, 7)
        .contentShape(Rectangle())
    }
}

/// Переключатель «Карта ⇄ Список» на экране индекса.
struct MapListSwitch: View {
    @Binding var showList: Bool

    var body: some View {
        HStack(spacing: 0) {
            seg("square.grid.2x2", on: !showList, label: "Map")
            seg("list.bullet", on: showList, label: "List")
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.gold.opacity(0.5), lineWidth: 1))
    }

    private func seg(_ symbol: String, on: Bool, label: LocalizedStringKey) -> some View {
        Button { showList = (symbol == "list.bullet") } label: {
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundColor(on ? Theme.bg : Theme.gold)
                .frame(width: 38, height: 30)
                .background(on ? Theme.gold : Color.clear)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}
