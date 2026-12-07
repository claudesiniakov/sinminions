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

    /// Однократный перенос со старой схемы: регистрируем приложение в SMAppService,
    /// и только при успехе удаляем агент запуска в LaunchAgents. Иначе неудачная
    /// регистрация (подпись, песочница) теряла бы автозапуск молча и навсегда.
    static func migrateFromLaunchAgent() {
        guard FileManager.default.fileExists(atPath: legacyPlistURL.path) else { return }
        let wasEnabled = (NSDictionary(contentsOf: legacyPlistURL)?["ProgramArguments"] as? [String])?.first != nil
        if wasEnabled, Bundle.main.bundleIdentifier != nil, !isEnabled {
            do {
                try enable()
            } catch {
                // Плазт оставляем: попытка повторится при следующем запуске.
                return
            }
        }
        try? FileManager.default.removeItem(at: legacyPlistURL)
    }
}
