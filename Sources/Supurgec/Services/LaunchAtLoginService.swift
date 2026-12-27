import Foundation
import ServiceManagement

enum LaunchAtLoginService {
    static let legacyPlistURL: URL = FileUtils.library
        .appendingPathComponent("LaunchAgents")
        .appendingPathComponent("com.eso.supurgec.menubar.plist")

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    private static let initializedKey = "login.sm.initialized"

    static func initializeIfNeeded() {
        if !UserDefaults.standard.bool(forKey: initializedKey) {
            setEnabled(true)
        } else if isEnabled {
            removeLegacyPlistIfPresent()
        }
    }

    private static func removeLegacyPlistIfPresent() {
        guard isEnabled, FileManager.default.fileExists(atPath: legacyPlistURL.path) else { return }
        let result = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())", legacyPlistURL.path])
        guard result.status == 0 || result.output.contains("Could not find service") else { return }
        do { try FileManager.default.removeItem(at: legacyPlistURL) }
        catch { NSLog("Eski başlatıcı kaldırılamadı. %@", error.localizedDescription) }
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status == .notRegistered { try service.register() }
                guard service.status == .enabled else { return false }
                UserDefaults.standard.set(true, forKey: initializedKey)
                removeLegacyPlistIfPresent()
            } else {
                if service.status != .notRegistered { try service.unregister() }
                guard service.status == .notRegistered else { return false }
            }
            return true
        } catch {
            return false
        }
    }
}
