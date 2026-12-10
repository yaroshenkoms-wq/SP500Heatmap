import Foundation

/// Последний удачный ответ сервера на диске (Caches/SnapshotCache). Нужен, чтобы при старте
/// сразу показать карту и не оставлять пустой экран без сети.
struct CacheEntry<T: Codable>: Codable {
    let savedAt: Date
    let value: T
}

enum DiskCache {
    /// Папка кэша; в тестах подменяется.
    static var directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SnapshotCache", isDirectory: true)
    }()

    private static func fileURL(_ key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return directory.appendingPathComponent(safe + ".json")
    }

    static func save<T: Codable>(_ value: T, key: String, date: Date = Date()) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(CacheEntry(savedAt: date, value: value))
            try data.write(to: fileURL(key), options: .atomic)
        } catch {
            // Кэш — только удобство: ошибка записи не мешает работе.
        }
    }

    static func load<T: Codable>(_ type: T.Type, key: String) -> CacheEntry<T>? {
        guard let data = try? Data(contentsOf: fileURL(key)) else { return nil }
        return try? JSONDecoder().decode(CacheEntry<T>.self, from: data)
    }

    static func remove(key: String) {
        try? FileManager.default.removeItem(at: fileURL(key))
    }
}

/// Встроенный снимок S&P 500 (Resources/snapshot_sp500.json), чтобы первый запуск без сети не показывал пустой экран.
/// Файл делает tools/make_bundled_snapshot.py.
struct BundledSnapshot: Codable {
    let asOf: String?
    let generatedAt: String?
    let hierarchy: [Sector]
    let performance: [String: PerformanceMetrics]

    enum CodingKeys: String, CodingKey { case asOf = "as_of", generatedAt = "generated_at", hierarchy, performance }

    static func load(index: String, bundle: Bundle = .main) -> BundledSnapshot? {
        guard index == "sp500",
              let url = bundle.url(forResource: "snapshot_sp500", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BundledSnapshot.self, from: data)
    }

    /// Дата снимка как Date (конец дня по UTC), для подписи «Данные на …».
    var date: Date? {
        guard let asOf else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: asOf)
    }
}

/// Подпись «Данные на <время>». У встроенного снимка есть только дата (полночь по UTC): время не показываем.
func dataAgeText(_ date: Date) -> String {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let c = utc.dateComponents([.hour, .minute, .second], from: date)
    let dateOnly = c.hour == 0 && c.minute == 0 && c.second == 0
    let text = dateOnly
        ? date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.locale, timeZone: utc.timeZone))
        : date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(AppLanguage.locale))
    return String(format: AppLanguage.string("Data as of %@", table: "Smart12"), text)
}
