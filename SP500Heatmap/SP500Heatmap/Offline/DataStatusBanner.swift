import SwiftUI

/// Полоса над картой: «Данные на <время>» (показан кэш или встроенный снимок) и, если связи нет, «Нет связи, повторить».
/// Когда данные свежие и связь есть, полоса не показывается.
struct DataStatusBanner: View {
    let cachedAt: Date?
    let offline: Bool
    let retry: () async -> Void
    @State private var retrying = false

    var body: some View {
        if offline || cachedAt != nil {
            HStack(spacing: 8) {
                Image(systemName: offline ? "wifi.slash" : "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundColor(offline ? Theme.danger : Theme.muted)
                VStack(alignment: .leading, spacing: 1) {
                    if offline {
                        Text("No connection", tableName: "Smart12")
                            .font(Theme.ui(.caption, weight: .semibold)).foregroundColor(Theme.text)
                    }
                    if let cachedAt {
                        Text(verbatim: dataAgeText(cachedAt))
                            .font(Theme.ui(.caption2)).foregroundColor(Theme.muted)
                    }
                }
                Spacer(minLength: 4)
                if retrying {
                    ProgressView().controlSize(.mini)
                } else if offline {
                    Button {
                        retrying = true
                        Task { await retry(); retrying = false }
                    } label: {
                        Text("Retry")
                            .font(Theme.ui(.caption, weight: .semibold))
                            .foregroundColor(Theme.gold)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .overlay(Capsule().stroke(Theme.goldLine, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Theme.bg2)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
            .accessibilityElement(children: .combine)
        }
    }
}
