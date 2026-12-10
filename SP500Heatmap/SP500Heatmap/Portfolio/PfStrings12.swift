import SwiftUI

// Строки версии 1.2 (вкладка «Портфель») лежат в отдельном каталоге Portfolios12.xcstrings (table "Portfolios12").
// Ключ — английский текст. Общие слова (Cancel, Save, Buy, Sell…) берутся из основного каталога.

extension Text {
    init(p12 key: LocalizedStringKey) { self.init(key, tableName: "Portfolios12") }
}

/// Строка из каталога Portfolios12 на языке приложения.
func p12(_ key: String) -> String { AppLanguage.string(key, table: "Portfolios12") }

/// То же с подстановкой значений: p12f("Imported %lld transactions", n).
func p12f(_ key: String, _ args: CVarArg...) -> String {
    String(format: p12(key), locale: AppLanguage.locale, arguments: args)
}

func pfTypeLabel(_ t: PfTxType) -> LocalizedStringKey {
    switch t {
    case .buy: return "Buy"
    case .sell: return "Sell"
    case .dividend: return "Dividend"
    }
}
