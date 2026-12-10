import SwiftUI

/// Кнопка ▶ на карте индекса: открывает полноэкранный проигрыватель.
struct ReplayButton: View {
    let sectors: [Sector]
    @State private var show = false

    var body: some View {
        Button { show = true } label: {
            Image(systemName: "play.fill")
                .font(.subheadline)
                .frame(width: 34, height: 34)
                .outlinedControl()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Market Replay", tableName: "Replay"))
        .fullScreenCover(isPresented: $show) { ReplayPlayerView(sectors: sectors) }
    }
}

struct ReplayPlayerView: View {
    let sectors: [Sector]
    @EnvironmentObject private var indexStore: IndexStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ReplayModel()
    @State private var showPeriods = false
    @State private var showExport = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content
            if model.phase == .ready { controls }
        }
        .themeScreen()
        .task {
            model.configure(indexId: indexStore.selectedId, universe: ReplayUniverse(sectors: sectors),
                            historyThrough: indexStore.current.historyThrough)
        }
        .onDisappear { model.stop() }
        #if DEBUG
        // `-replayExport 1`: после загрузки сразу открыть окно экспорта и начать рендер (проверка на симуляторе).
        .onChange(of: model.phase) { _, phase in
            if phase == .ready, UserDefaults.standard.bool(forKey: "replayExport") { model.pause(); showExport = true }
        }
        #endif
        .sheet(isPresented: $showPeriods) {
            ReplayPeriodSheet(model: model).presentationDetents([.large])
        }
        .sheet(isPresented: $showExport) {
            if let job = exportJob {
                ReplayExportSheet(job: job).presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: Верхняя панель

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { model.stop(); dismiss() } label: {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34).outlinedControl()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close", tableName: "Replay"))

            VStack(alignment: .leading, spacing: 0) {
                Text("Market Replay", tableName: "Replay")
                    .font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
                Text(verbatim: indexStore.current.flag + " " + indexStore.current.name)
                    .font(Theme.serif(.title3)).foregroundColor(Theme.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            Spacer(minLength: 4)
            Button { model.pause(); showPeriods = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.footnote)
                    Text(verbatim: model.period.map(model.periodTitle) ?? "")
                        .font(Theme.ui(.footnote, weight: .medium)).lineLimit(1).minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 10).frame(height: 34).outlinedControl()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Period", tableName: "Replay"))
            Button { model.pause(); showExport = true } label: {
                Image(systemName: "square.and.arrow.down").font(.subheadline)
                    .frame(width: 34, height: 34).outlinedControl()
            }
            .buttonStyle(.plain)
            .disabled(model.phase != .ready)
            .opacity(model.phase == .ready ? 1 : 0.4)
            .accessibilityLabel(Text("Save video", tableName: "Replay"))
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: Центр

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView().tint(Theme.gold)
                Text("Loading…", tableName: "Replay").font(Theme.ui(.footnote)).foregroundColor(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            VStack(spacing: 12) {
                Text("Could not load replay data.", tableName: "Replay")
                    .font(Theme.ui(.subheadline)).foregroundColor(Theme.text).multilineTextAlignment(.center)
                Button { model.load() } label: { Text("Retry", tableName: "Replay") }
                    .buttonStyle(OutlinedButtonStyle())
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            if let data = model.data {
                let values = model.currentValues()
                let lines = model.captionLines(at: model.position)
                ReplayMapView(data: data, universe: model.universe, values: values, cap: model.colorCap,
                              highlight: Set(lines.map(\.ticker)))
                    .padding(.horizontal, 6)
                    .overlay(alignment: .top) { ReplayCaptionRibbon(lines: lines).padding(.top, 10) }
                    .frame(maxHeight: .infinity)
            }
        }
    }

    // MARK: Управление

    private var controls: some View {
        let values = model.currentValues()
        return VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: model.dateText(at: model.position))
                    .font(Theme.serif(.title2)).foregroundColor(Theme.text)
                Spacer()
                if let avg = model.average(of: values) {
                    Text(verbatim: ReplayMath.signedPercent(avg, locale: AppLanguage.locale))
                        .font(Theme.ui(.title3, weight: .medium))
                        .foregroundColor(Theme.changeColor(avg))
                }
            }
            Slider(value: Binding(get: { model.position }, set: { model.scrub(to: $0) }),
                   in: 0...max(1, model.maxPosition),
                   onEditingChanged: { editing in if editing { model.pause() } })
                .tint(Theme.gold)
            HStack(spacing: 12) {
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : (model.atEnd ? "arrow.counterclockwise" : "play.fill"))
                        .font(.title3)
                        .frame(width: 52, height: 40).outlinedControl()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isPlaying ? Text("Pause", tableName: "Replay") : Text("Play", tableName: "Replay"))
                Spacer()
                HStack(spacing: 6) {
                    ForEach(ReplayModel.speeds, id: \.self) { s in
                        Button { model.speed = s } label: {
                            Text(verbatim: s == 0.5 ? "0.5×" : "\(Int(s))×").themeChip(selected: model.speed == s)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Speed", tableName: "Replay"))
            }
            Text("Colors show the change since the start of the period.", tableName: "Replay")
                .font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: 760)
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(Theme.bg)
    }

    private var exportJob: ReplayExportJob? {
        guard let data = model.data, let period = model.period else { return nil }
        return ReplayExportJob(data: data, universe: model.universe, captions: model.captions, reasons: model.reasons,
                               title: indexStore.current.name, rangeText: ReplayModel.rangeText(period),
                               cap: model.colorCap, capsByTicker: model.universe.caps)
    }
}

// MARK: Выбор периода

struct ReplayPeriodSheet: View {
    @ObservedObject var model: ReplayModel
    @Environment(\.dismiss) private var dismiss
    @State private var from = Calendar.current.date(byAdding: .month, value: -3, to: Date()) ?? Date()
    @State private var to = Date()

    private let standard: [(ReplayPeriod.Kind, String)] = [
        (.week, "Last week"), (.month, "Last month"), (.ytd, "Year to date"), (.year, "Last year"), (.fiveYears, "5 years"),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(standard, id: \.0) { kind, key in
                        row(Text(LocalizedStringKey(key), tableName: "Replay"),
                            selected: model.period?.kind == kind) {
                            if let p = ReplayMath.period(kind, end: model.endDate) { choose(p) }
                        }
                    }
                }
                Section {
                    DatePicker(selection: $from, in: ...to, displayedComponents: .date) { Text("From", tableName: "Replay") }
                    DatePicker(selection: $to, in: from...Date(), displayedComponents: .date) { Text("To", tableName: "Replay") }
                    Button {
                        choose(ReplayPeriod(kind: .custom, presetId: nil, from: ReplayMath.format(from), to: ReplayMath.format(to)))
                    } label: { Text("Apply", tableName: "Replay").foregroundColor(Theme.gold) }
                    .disabled(to.timeIntervalSince(from) < 86_400 * 2)
                } header: { Text("Custom dates", tableName: "Replay") }
                Section {
                    ForEach(model.presets) { preset in
                        row(Text(verbatim: ReplayPresets.titleKey(preset.id).map { AppLanguage.string($0, table: "Replay") }
                                 ?? "\(preset.from.prefix(4))–\(preset.to.prefix(4))"),
                            selected: model.period?.presetId == preset.id) {
                            choose(ReplayPeriod(kind: .preset, presetId: preset.id, from: preset.from, to: preset.to))
                        }
                    }
                } header: { Text("Historical events", tableName: "Replay") }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(Text("Period", tableName: "Replay"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Close", tableName: "Replay") }.tint(Theme.gold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func choose(_ p: ReplayPeriod) {
        model.select(p)
        dismiss()
    }

    private func row(_ title: Text, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                title.foregroundColor(Theme.text)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundColor(Theme.gold) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.panel)
    }
}

#if DEBUG
/// `-openScreen replay`: грузит иерархию индекса (или берёт мини-набор, если сервера нет) и открывает проигрыватель.
struct ReplayDebugLauncher: View {
    @EnvironmentObject private var indexStore: IndexStore
    @State private var sectors: [Sector]?

    var body: some View {
        Group {
            if let sectors { ReplayPlayerView(sectors: sectors) } else { Theme.bg.ignoresSafeArea() }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            sectors = (try? await NetworkService.shared.fetchMarketHierarchy(index: indexStore.apiIndexId)) ?? []
        }
    }
}
#endif
