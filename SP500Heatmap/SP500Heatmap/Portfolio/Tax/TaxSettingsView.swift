import SwiftUI

/// Выбор страны налогового резидентства и параметров (ставка, статус, режим). Открывается из Настроек и с экрана «Налоги».
struct TaxSettingsView: View {
    @ObservedObject private var prefs = TaxPrefs.shared
    @State private var rateText = ""

    var body: some View {
        let code = prefs.resolved
        let c = TaxRules.country(code)
        Form {
            Section {
                Picker(selection: $prefs.country) {
                    Text(tax: "tax.country.auto").tag(TaxPrefs.auto)
                    ForEach(TaxRules.order, id: \.self) { Text(verbatim: pfCountryName($0)).tag($0) }
                    Text(tax: "tax.country.other").tag(TaxRules.other)
                } label: { Text(tax: "tax.country") }
                .accessibilityIdentifier("taxCountryPicker")
                if prefs.country == TaxPrefs.auto {
                    HStack {
                        Text(tax: "tax.country.detected").foregroundColor(Theme.muted)
                        Spacer()
                        Text(verbatim: taxCountryName(code))
                    }
                }
                Toggle(isOn: $prefs.brokerAbroad) { Text(tax: "tax.brokerAbroad") }
            } footer: {
                Text(tax: "tax.brokerAbroad.footer")
            }

            if let c {
                Section { countryFields(code, c) } header: { Text(tax: "tax.settings.for \(pfCountryName(code))") }
            }
            Section { Text(tax: "tax.disclaimer").font(Theme.ui(.footnote)).foregroundColor(Theme.muted) }
        }
        .scrollContentBackground(.hidden)
        .themeScreen()
        .navigationTitle(Text(tax: "tax.settings"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func countryFields(_ code: String, _ c: TaxCountry) -> some View {
        if c.kind == "us" {
            Picker(selection: $prefs.usStatus) {
                Text(tax: "tax.us.single").tag("single")
                Text(tax: "tax.us.mfj").tag("mfj")
                Text(tax: "tax.us.hoh").tag("hoh")
                Text(tax: "tax.us.mfs").tag("mfs")
            } label: { Text(tax: "tax.us.status") }
            HStack {
                Text(tax: "tax.us.income")
                Spacer()
                TextField("", value: $prefs.usIncome, format: .number)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 120)
            }
        }
        if let opts = c.ordinary, c.kind == "us" {
            ratePicker(code, opts: opts, def: c.defaultRate ?? opts[0], label: "tax.us.ordinary") { taxPercent($0) }
        }
        if c.kind == "gb" {
            Picker(selection: $prefs.gbBand) {
                Text(tax: "tax.gb.basic").tag(0)
                Text(tax: "tax.gb.higher").tag(1)
                Text(tax: "tax.gb.additional").tag(2)
            } label: { Text(tax: "tax.gb.band") }
        }
        if c.kind == "au", let opts = c.options, let b = c.brackets {
            ratePicker(code, opts: opts, def: opts.count > 2 ? opts[2] : opts[0], label: "tax.au.bracket") { r in
                guard let i = opts.firstIndex(of: r) else { return taxPercent(r) }
                if let up = b[i][0] { return txf("tax.upTo", pfMoney(up, c.cur), taxPercent(r)) }
                return txf("tax.above", pfMoney(b[i - 1][0] ?? 0, c.cur), taxPercent(r))
            }
        }
        if let f = c.userField {
            HStack {
                Text(tax: "tax.rate.marginal")
                Spacer()
                TextField("", text: $rateText)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 80)
                    .onAppear { rateText = String(format: "%g", (prefs.rate(code) ?? f.default) * 100) }
                    .onChange(of: rateText) { _, v in
                        if let p = pfParse(v) { prefs.setRate(code, min(max(p, 0), f.max * 100) / 100) }
                    }
                Text(verbatim: "%").foregroundColor(Theme.muted)
            }
        }
        if let ch = c.channels {
            Picker(selection: Binding(get: { prefs.channel(code) ?? ch[0 + (code == "BR" ? 1 : 0)] },
                                      set: { prefs.setChannel(code, $0) })) {
                ForEach(ch, id: \.self) { Text(tax: LocalizedStringKey("tax.\(code.lowercased()).\($0)")).tag($0) }
            } label: { Text(tax: LocalizedStringKey(code == "BR" ? "tax.br.channel" : "tax.it.channel")) }
        }
        if c.kind == "box3" || (c.userField == nil && c.kind != "us" && c.kind != "gb" && c.kind != "au" && c.channels == nil) {
            Text(tax: "tax.noExtraSettings").foregroundColor(Theme.muted)
        }
    }

    private func ratePicker(_ code: String, opts: [Double], def: Double, label: String, text: @escaping (Double) -> String) -> some View {
        Picker(selection: Binding(get: { prefs.rate(code) ?? def }, set: { prefs.setRate(code, $0) })) {
            ForEach(opts, id: \.self) { Text(verbatim: text($0)).tag($0) }
        } label: { Text(tax: LocalizedStringKey(label)) }
    }
}
