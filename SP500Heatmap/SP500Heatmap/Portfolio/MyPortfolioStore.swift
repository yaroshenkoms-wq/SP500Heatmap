import SwiftUI

// MARK: Облако (iCloud KVS) — за протоколом, чтобы тестировать без iCloud

protocol PfCloud: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data, forKey key: String)
    func remove(forKey key: String)
    var allKeys: [String] { get }
    func synchronize()
}

final class PfSystemCloud: PfCloud {
    private var store: NSUbiquitousKeyValueStore { .default }
    func data(forKey key: String) -> Data? { store.data(forKey: key) }
    func set(_ data: Data, forKey key: String) { store.set(data, forKey: key) }
    func remove(forKey key: String) { store.removeObject(forKey: key) }
    var allKeys: [String] { Array(store.dictionaryRepresentation.keys) }
    func synchronize() { store.synchronize() }
}

/// Личные портфели (формат 2, версия приложения 1.2).
///
/// Хранение:
/// - основная копия — файл `my_portfolios_v2.json` в контейнере App Group: `{"v":2,"p":[портфели]}`;
/// - зеркало в iCloud KVS: ОДИН ключ на портфель — `pfv2.<uuid>` со сжатым (zlib) JSON портфеля.
///   Общий лимит KVS — 1 МБ на приложение (и 1 МБ на ключ), поэтому для портфелей отведено 700 КБ суммарно;
///   что не влезло — остаётся только на устройстве (`skippedIds`), остальные синхронизируются как обычно;
/// - слияние по времени правки каждого портфеля: побеждает более поздняя; удалённый портфель — «могила» (без сделок) 90 дней.
///
/// Миграция с версии 1.1 (один массив `[MyPortfolio]` в `my_portfolios.json` и в ключе `myPortfoliosV1`):
/// при первом запуске, если файла формата 2 ещё нет, читаем старый файл; старый ключ iCloud сливаем всегда, пока он есть.
/// Старый файл не меняем (откат на 1.1 не теряет данные). Старый ключ iCloud удаляем только после того,
/// как всё записано в новый формат без пропусков.
@MainActor
final class MyPortfolioStore: ObservableObject {
    static let shared = MyPortfolioStore()

    nonisolated static let cloudPrefix = "pfv2."
    nonisolated static let legacyCloudKey = "myPortfoliosV1"
    nonisolated static let cloudBudget = 700_000
    private static let selectedKey = "myPortfolioSelected"
    private static let showAllKey = "myPortfolioShowAll"
    private static let tombstoneAge: Double = 90 * 86400

    @Published private(set) var all: [MyPortfolio] = []
    /// id портфелей, не влезших в iCloud (хранятся только на этом устройстве).
    @Published private(set) var skippedIds: Set<UUID> = []
    var cloudSkipped: Bool { !skippedIds.isEmpty }
    @Published var selectedId: UUID? {
        didSet { defaults.set(selectedId?.uuidString, forKey: Self.selectedKey) }
    }
    /// Режим «Все портфели вместе».
    @Published var showAll: Bool {
        didSet { defaults.set(showAll, forKey: Self.showAllKey) }
    }

    private let cloud: PfCloud?
    private let fileURL: URL
    private let defaults: UserDefaults
    private var lastCloud: [UUID: Data] = [:]
    private var observer: NSObjectProtocol?

    /// Живые портфели в заданном порядке.
    var portfolios: [MyPortfolio] {
        all.filter { !$0.deleted }.enumerated()
            .sorted { ($0.element.sort, $0.offset) < ($1.element.sort, $1.offset) }.map(\.element)
    }

    var selected: MyPortfolio? {
        portfolios.first { $0.id == selectedId } ?? portfolios.first
    }

    /// Что показывает вкладка: один портфель или все вместе (для двух и более).
    var isCombined: Bool { showAll && portfolios.count > 1 }

    /// `fileURL`, `cloud`, `defaults` и `legacyFileURL` нужны тестам; приложение пользуется `shared`.
    init(fileURL: URL? = nil, useCloud: Bool = true, cloud: PfCloud? = nil,
         defaults: UserDefaults = .standard, legacyFileURL: URL? = nil) {
        self.defaults = defaults
        let dir = AppGroup.containerURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.fileURL = fileURL ?? dir.appendingPathComponent("my_portfolios_v2.json")
        let legacy = legacyFileURL ?? (fileURL == nil ? dir.appendingPathComponent("my_portfolios.json") : nil)
        self.cloud = useCloud ? (cloud ?? PfSystemCloud()) : nil
        selectedId = defaults.string(forKey: Self.selectedKey).flatMap(UUID.init)
        showAll = defaults.bool(forKey: Self.showAllKey)

        var migrated = false
        if let data = try? Data(contentsOf: self.fileURL), let saved = Self.decodeFile(data) {
            all = saved
        } else if let legacy, let data = try? Data(contentsOf: legacy),
                  let old = try? JSONDecoder().decode([MyPortfolio].self, from: data) {
            all = old
            migrated = true
        }
        var legacyMerged = false
        if self.cloud != nil { legacyMerged = mergeCloud() }
        if migrated || legacyMerged { persist(removeLegacyKey: legacyMerged) }
        if let cloud = self.cloud as? PfSystemCloud {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let removeLegacy = self.mergeCloud()
                    self.persist(removeLegacyKey: removeLegacy)
                }
            }
            cloud.synchronize()
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    // MARK: правки

    @discardableResult
    func create(name: String, base: PfBase) -> MyPortfolio {
        var p = MyPortfolio(name: name.trimmingCharacters(in: .whitespacesAndNewlines), baseCurrency: base)
        p.sort = (all.filter { !$0.deleted }.map(\.sort).max() ?? -1) + 1
        all.append(p)
        selectedId = p.id
        showAll = false
        persist()
        return p
    }

    func update(_ portfolio: MyPortfolio) {
        guard let i = all.firstIndex(where: { $0.id == portfolio.id }) else { return }
        var p = portfolio
        p.updated = Date().timeIntervalSince1970
        all[i] = p
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        guard var p = all.first(where: { $0.id == id }) else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        p.name = n
        update(p)
    }

    func setBase(_ id: UUID, _ base: PfBase) {
        guard var p = all.first(where: { $0.id == id }) else { return }
        p.baseCurrency = base
        update(p)
    }

    /// Переставляет портфели (как `onMove` у списка) и сохраняет порядок.
    func move(from source: IndexSet, to destination: Int) {
        var list = portfolios
        list.move(fromOffsets: source, toOffset: destination)
        let now = Date().timeIntervalSince1970
        for (n, p) in list.enumerated() {
            guard let i = all.firstIndex(where: { $0.id == p.id }), all[i].sort != n else { continue }
            all[i].sort = n
            all[i].updated = now
        }
        persist()
    }

    func delete(_ id: UUID) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].deleted = true
        all[i].transactions = []
        all[i].updated = Date().timeIntervalSince1970
        if selectedId == id { selectedId = portfolios.first?.id }
        persist()
    }

    func upsert(_ txn: MyPortfolio.Transaction, in portfolioId: UUID) {
        guard var p = all.first(where: { $0.id == portfolioId }) else { return }
        if let i = p.transactions.firstIndex(where: { $0.id == txn.id }) { p.transactions[i] = txn } else { p.transactions.append(txn) }
        update(p)
    }

    func deleteTransactions(_ ids: Set<UUID>, in portfolioId: UUID) {
        guard var p = all.first(where: { $0.id == portfolioId }) else { return }
        p.transactions.removeAll { ids.contains($0.id) }
        update(p)
    }

    func add(_ txns: [MyPortfolio.Transaction], to portfolioId: UUID) {
        guard var p = all.first(where: { $0.id == portfolioId }) else { return }
        p.transactions.append(contentsOf: txns)
        update(p)
    }

    // MARK: внутреннее

    private struct FileEnvelope: Codable {
        var v: Int
        var p: [MyPortfolio]
    }

    nonisolated static func encodeFile(_ portfolios: [MyPortfolio]) -> Data? {
        try? JSONEncoder().encode(FileEnvelope(v: 2, p: portfolios))
    }

    nonisolated static func decodeFile(_ data: Data) -> [MyPortfolio]? {
        try? JSONDecoder().decode(FileEnvelope.self, from: data).p
    }

    nonisolated static func compress(_ data: Data) -> Data? {
        try? (data as NSData).compressed(using: .zlib) as Data
    }

    nonisolated static func decompress(_ data: Data) -> Data? {
        try? (data as NSData).decompressed(using: .zlib) as Data
    }

    /// Подтягивает из облака новые и изменённые портфели (формат 2 и, пока есть, старый ключ формата 1).
    /// Возвращает true, если старый ключ был успешно прочитан (его можно будет удалить после записи).
    @discardableResult
    private func mergeCloud() -> Bool {
        guard let cloud else { return false }
        var remote: [MyPortfolio] = []
        for key in cloud.allKeys where key.hasPrefix(Self.cloudPrefix) {
            if let raw = cloud.data(forKey: key), let json = Self.decompress(raw),
               let p = try? JSONDecoder().decode(MyPortfolio.self, from: json) {
                remote.append(p)
                lastCloud[p.id] = raw
            }
        }
        var legacyRead = false
        if let data = cloud.data(forKey: Self.legacyCloudKey),
           let old = try? JSONDecoder().decode([MyPortfolio].self, from: data) {
            remote += old
            legacyRead = true
        }
        all = Self.merge(local: all, remote: remote)
        return legacyRead
    }

    /// Слияние двух копий: по каждому id побеждает более поздняя правка.
    nonisolated static func merge(local: [MyPortfolio], remote: [MyPortfolio]) -> [MyPortfolio] {
        var result = local
        for r in remote {
            if let i = result.firstIndex(where: { $0.id == r.id }) {
                if r.updated > result[i].updated { result[i] = r }
            } else {
                result.append(r)
            }
        }
        return result
    }

    private func persist(removeLegacyKey: Bool = false) {
        let cutoff = Date().timeIntervalSince1970 - Self.tombstoneAge
        let dropped = all.filter { $0.deleted && $0.updated <= cutoff }
        all = all.filter { !$0.deleted || $0.updated > cutoff }
        if let data = Self.encodeFile(all) { try? data.write(to: fileURL, options: .atomic) }
        guard let cloud else { return }
        for p in dropped { cloud.remove(forKey: Self.cloudPrefix + p.id.uuidString); lastCloud[p.id] = nil }

        var used = 0
        var skipped: Set<UUID> = []
        for p in all.sorted(by: { $0.updated > $1.updated }) {
            let key = Self.cloudPrefix + p.id.uuidString
            guard let json = try? JSONEncoder().encode(p), let packed = Self.compress(json), used + packed.count <= Self.cloudBudget else {
                skipped.insert(p.id)
                if lastCloud[p.id] != nil { cloud.remove(forKey: key); lastCloud[p.id] = nil }
                continue
            }
            used += packed.count
            if lastCloud[p.id] != packed { cloud.set(packed, forKey: key); lastCloud[p.id] = packed }
        }
        skippedIds = skipped
        if removeLegacyKey, skipped.isEmpty, cloud.data(forKey: Self.legacyCloudKey) != nil {
            cloud.remove(forKey: Self.legacyCloudKey)
        }
        cloud.synchronize()
    }
}
