import SwiftUI

// Строки модуля «Налоги» лежат в каталоге Tax12.xcstrings (table "Tax12"); ключи — id вида "tax.title".
extension Text {
    init(tax key: LocalizedStringKey) { self.init(key, tableName: "Tax12") }
}

func tx(_ key: String) -> String { AppLanguage.string(key, table: "Tax12") }

func txf(_ key: String, _ args: CVarArg...) -> String {
    String(format: tx(key), locale: AppLanguage.locale, arguments: args)
}

/// Налоговые настройки пользователя (на устройстве, UserDefaults).
/// Ключ `taxCountry` можно задать аргументом запуска для проверки: `-taxCountry ES`.
final class TaxPrefs: ObservableObject {
    static let shared = TaxPrefs()
    static let auto = "auto"

    private let defaults: UserDefaults

    @Published var country: String { didSet { defaults.set(country, forKey: "taxCountry") } }
    /// 0 — текущий налоговый год.
    @Published var yearChoice: Int { didSet { defaults.set(yearChoice, forKey: "taxYear") } }
    @Published var brokerAbroad: Bool { didSet { defaults.set(brokerAbroad, forKey: "taxBrokerAbroad") } }
    @Published var usStatus: String { didSet { defaults.set(usStatus, forKey: "taxUSStatus") } }
    @Published var usIncome: Double { didSet { defaults.set(usIncome, forKey: "taxUSIncome") } }
    @Published var gbBand: Int { didSet { defaults.set(gbBand, forKey: "taxGBBand") } }
    @Published private(set) var rates: [String: Double] { didSet { defaults.set(rates, forKey: "taxRates") } }
    @Published private(set) var channels: [String: String] { didSet { defaults.set(channels, forKey: "taxChannels") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        country = defaults.string(forKey: "taxCountry") ?? Self.auto
        yearChoice = defaults.integer(forKey: "taxYear")
        brokerAbroad = defaults.object(forKey: "taxBrokerAbroad") as? Bool ?? true
        usStatus = defaults.string(forKey: "taxUSStatus") ?? "single"
        usIncome = defaults.object(forKey: "taxUSIncome") as? Double ?? 60000
        gbBand = defaults.integer(forKey: "taxGBBand")
        rates = defaults.dictionary(forKey: "taxRates") as? [String: Double] ?? [:]
        channels = defaults.dictionary(forKey: "taxChannels") as? [String: String] ?? [:]
    }

    /// Страна расчёта: выбранная или по региону устройства; иначе «Другая страна».
    var resolved: String {
        if country == Self.auto { return TaxRules.defaultCode() }
        return TaxRules.country(country) != nil ? country : TaxRules.other
    }

    func rate(_ code: String) -> Double? { rates[code] }
    func setRate(_ code: String, _ value: Double?) { rates[code] = value }
    func channel(_ code: String) -> String? { channels[code] }
    func setChannel(_ code: String, _ value: String?) { channels[code] = value }

    func settings(for code: String) -> TaxSettings {
        TaxSettings(channel: channels[code], userRate: rates[code], usStatus: usStatus, usIncome: usIncome, gbBand: gbBand)
    }
}

/// Дата "yyyy-MM-dd" для показа.
func taxDate(_ day: String) -> String {
    guard let d = PfDay.date(day) else { return day }
    let f = DateFormatter()
    f.locale = AppLanguage.locale
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateStyle = .medium
    return f.string(from: d)
}

func taxPercent(_ rate: Double) -> String {
    rate.formatted(.percent.precision(.fractionLength(0...2)).locale(AppLanguage.locale))
}

func taxCountryName(_ code: String) -> String {
    code == TaxRules.other ? tx("tax.country.other") : pfCountryName(code)
}
