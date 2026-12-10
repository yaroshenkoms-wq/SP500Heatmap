import SwiftUI
import LocalAuthentication

/// Проверка владельца устройства: Face ID / Touch ID, а если их нет или не сработали — код-пароль устройства.
protocol PfAuthenticator {
    func canAuthenticate() -> Bool
    func authenticate(reason: String) async -> Bool
}

struct PfSystemAuthenticator: PfAuthenticator {
    func canAuthenticate() -> Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = nil
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

/// Защита личных портфелей. Включается в Настройках; закрывает вкладку «Портфель» при открытии
/// приложения и при возврате из фона, а также содержимое в переключателе приложений.
@MainActor
final class PfLock: ObservableObject {
    static let shared = PfLock()
    static let enabledKey = "protectPortfolios"

    @Published private(set) var isUnlocked = false
    private let authenticator: PfAuthenticator
    private let defaults: UserDefaults
    private var busy = false

    init(authenticator: PfAuthenticator = PfSystemAuthenticator(), defaults: UserDefaults = .standard) {
        self.authenticator = authenticator
        self.defaults = defaults
    }

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }
    /// Показывать замок вместо содержимого.
    var needsUnlock: Bool { isEnabled && !isUnlocked }
    var isAvailable: Bool { authenticator.canAuthenticate() }

    func lock() { isUnlocked = false; objectWillChange.send() }

    /// Приложение ушло в фон — закрываем.
    func scenePhaseChanged(_ phase: ScenePhase) {
        if phase == .background { lock() }
    }

    /// Просит Face ID / код. Если защита выключена — сразу «открыто».
    @discardableResult
    func unlock() async -> Bool {
        guard isEnabled else { isUnlocked = true; return true }
        if isUnlocked { return true }
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        let ok = await authenticator.authenticate(reason: p12("Unlock your portfolios"))
        if ok { isUnlocked = true }
        return ok
    }

    enum Change { case done, unavailable, cancelled }

    /// Включение и выключение защиты подтверждаются Face ID / кодом: чужой человек с открытым телефоном не отключит её.
    func setEnabled(_ on: Bool) async -> Change {
        guard on != isEnabled else { return .done }
        guard authenticator.canAuthenticate() else { return on ? .unavailable : .done }
        let ok = await authenticator.authenticate(reason: p12(on ? "Confirm to protect your portfolios" : "Confirm to turn off protection"))
        guard ok else { return .cancelled }
        defaults.set(on, forKey: Self.enabledKey)
        isUnlocked = true
        objectWillChange.send()
        return .done
    }
}

/// Экран-замок вместо содержимого вкладки.
struct PfLockedView: View {
    @ObservedObject var lock: PfLock
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundColor(Theme.gold)
            Text(p12: "Portfolios are locked").font(Theme.serif(.title2)).foregroundColor(Theme.text)
            Text(p12: "Use Face ID or your device passcode to see your portfolios.")
                .font(Theme.ui(.subheadline)).foregroundColor(Theme.muted).multilineTextAlignment(.center)
            Button { Task { await lock.unlock() } } label: { Text(p12: "Unlock") }
                .buttonStyle(OutlinedButtonStyle())
                .accessibilityIdentifier("unlockPortfolios")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themeScreen()
    }
}

extension View {
    /// Закрывает содержимое замком, пока защита включена и портфели не открыты; сама просит Face ID, когда приложение активно.
    func pfLockGate(_ lock: PfLock = .shared) -> some View { modifier(PfLockGate(lock: lock)) }
}

private struct PfLockGate: ViewModifier {
    @ObservedObject var lock: PfLock
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        // В переключателе приложений (phase != active) содержимое тоже скрыто, если защита включена.
        let covered = lock.isEnabled && (!lock.isUnlocked || phase != .active)
        ZStack {
            if covered { PfLockedView(lock: lock) } else { content }
        }
        .onChange(of: phase) { _, new in lock.scenePhaseChanged(new) }
        .task(id: phase) {
            if phase == .active, lock.needsUnlock { await lock.unlock() }
        }
    }
}
