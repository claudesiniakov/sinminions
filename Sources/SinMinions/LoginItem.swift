import Foundation
import ServiceManagement

/// Автозапуск при входе в систему — штатный SMAppService (macOS 14+).
/// Статус синхронизирован с «Объектами входа» в Системных настройках: отключение там
/// сразу видно в настройках приложения, и наоборот. Путь приложения служба отслеживает сама.
@MainActor
enum LoginItem {
    /// Метка старого агента запуска: записи в ~/Library/LaunchAgents переносятся на SMAppService.
    static let legacyLabel = "com.claudesiniakov.sinminions.login"

    private static var legacyPlistURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/LaunchAgents/\(legacyLabel).plist")
    }

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func enable() throws {
        guard Bundle.main.bundleIdentifier != nil else { return }
        try SMAppService.mainApp.register()
    }

    static func disable() throws {
        guard Bundle.main.bundleIdentifier != nil else { return }
        try SMAppService.mainApp.unregister()
    }

    /// Однократный перенос со старой схемы: агент запуска в LaunchAgents удаляем,
    /// взамен регистрируем приложение в SMAppService (если оно было включено).
    static func migrateFromLaunchAgent() {
        guard FileManager.default.fileExists(atPath: legacyPlistURL.path) else { return }
        let wasEnabled = (NSDictionary(contentsOf: legacyPlistURL)?["ProgramArguments"] as? [String])?.first != nil
        try? FileManager.default.removeItem(at: legacyPlistURL)
        if wasEnabled, Bundle.main.bundleIdentifier != nil {
            try? enable()
        }
    }
}
