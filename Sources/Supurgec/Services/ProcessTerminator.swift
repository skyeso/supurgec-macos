import Foundation
import AppKit
import Darwin

// MARK: - Kademeli Süreç Sonlandırma ve Sistem Koruma Motoru

enum ProcessTerminationOutcome: Sendable {
    /// Uygulama ve kullanıcıya ait tüm süreçler tamamen kapatıldı.
    case terminated(forced: Bool)
    /// Kullanıcı arayüzü / ana uygulama kapandı; ancak root yetkili arka plan daemon'ı (ör. warp-svc / CloudflareWARP) çalışmaya devam ediyor.
    case appClosedRootDaemonRemains(remainingRootPIDs: [Int32], daemonNames: [String])
    /// Kapatılan süreç launchd (KeepAlive) tarafından 1-2 sn içinde otomatik geri başlatıldı.
    case relaunchedByKeepAlive(newPIDs: [Int32])
    /// Grup tamamen root yetkili olduğu için normal kullanıcı yetkisiyle kapatılamadı (EPERM).
    case requiresAdmin(rootPIDs: [Int32])
    /// Sistem korumalı macOS bileşeni.
    case systemProtected
    /// Başka bir nedenle sonlandırılamadı.
    case failed(reason: String)

    func userMessage(for processName: String) -> String {
        switch self {
        case .terminated(let forced):
            return forced
                ? "✓ \(processName) yanıt vermediği için zorla sonlandırıldı."
                : "✓ \(processName) sonlandırıldı."
        case .appClosedRootDaemonRemains(_, let names):
            let detail = names.isEmpty ? "arka plan servisi" : names.joined(separator: ", ")
            return "✓ \(processName) arayüzü kapatıldı (yönetici yetkili \(detail) arka planda çalışmaya devam ediyor)."
        case .relaunchedByKeepAlive:
            return "⚠️ \(processName) kapatıldı ancak arka plan servisi (LaunchAgent / KeepAlive) tarafından otomatik yeniden başlatıldı."
        case .requiresAdmin:
            return "🔒 \(processName) yönetici (root) yetkisiyle çalıştığı için yönetici izni gerekiyor."
        case .systemProtected:
            return "\(processName) macOS tarafından korunan bir sistem bileşenidir; sonlandırılamaz."
        case .failed(let reason):
            return "\(processName) sonlandırılamadı: \(reason)"
        }
    }

    /// Satırın listeden anında düşürülmesi gerekip gerekmediği (en azından kullanıcı uygulaması kapandıysa).
    var didCloseUserProcesses: Bool {
        switch self {
        case .terminated, .appClosedRootDaemonRemains:
            return true
        case .relaunchedByKeepAlive, .requiresAdmin, .systemProtected, .failed:
            return false
        }
    }

    /// Yönetici onayıyla zorla kapatma seçeneği sunulabilecek root süreç PID'leri.
    var adminTargetPIDs: [Int32] {
        switch self {
        case .requiresAdmin(let pids), .appClosedRootDaemonRemains(let pids, _):
            return pids
        default:
            return []
        }
    }
}

/// Örnekleme ile kullanıcı onayı arasında PID başka bir sürece atanabilir.
struct ProcessIdentity: Hashable, Sendable {
    let pid: pid_t
    let uid: uid_t
    let seconds: UInt64
    let microseconds: UInt64
    let path: String

    var key: String { "pid:\(pid):\(seconds):\(microseconds)" }
    var applicationPath: String? { Self.applicationPath(in: path) }

    static func applicationPath(in path: String) -> String? {
        guard let range = path.range(of: ".app/Contents/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }
    var current: Bool { Self.capture(pid) == self }
    var baseName: String { (path as NSString).lastPathComponent }

    struct Info: Equatable, Sendable {
        let uid: uid_t
        let parent: pid_t
        let seconds: UInt64
        let microseconds: UInt64
    }

    static func info(for pid: pid_t) -> Info? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, length) == length {
            guard info.pbi_pid == UInt32(pid), info.pbi_start_tvsec > 0 else { return nil }
            return Info(uid: info.pbi_uid, parent: pid_t(info.pbi_ppid),
                        seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
        } else {
            // Farklı UID için libproc ayrıntıları kısıtlıysa çekirdeğin BSD kaydını dene.
            var entry = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &entry, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size,
                  entry.kp_proc.p_pid == pid else { return nil }
            let start = entry.kp_proc.p_starttime
            guard start.tv_sec > 0, start.tv_usec >= 0 else { return nil }
            return Info(uid: entry.kp_eproc.e_ucred.cr_uid, parent: entry.kp_eproc.e_ppid,
                        seconds: UInt64(start.tv_sec), microseconds: UInt64(start.tv_usec))
        }
    }

    static func executablePath(for pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, 4096) > 0, let path = String(validatingUTF8: buffer),
              path.hasPrefix("/") else { return nil }
        return path
    }

    static func capture(_ pid: pid_t) -> Self? {
        guard let info = info(for: pid), let path = executablePath(for: pid) else { return nil }
        return Self(pid: pid, uid: info.uid, seconds: info.seconds, microseconds: info.microseconds, path: path)
    }

    static func table() async -> Set<Self>? {
        await Task.detached(priority: .userInitiated) {
            let count = proc_listallpids(nil, 0)
            guard count > 0 else { return nil }
            var ids = [pid_t](repeating: 0, count: Int(count) + 128)
            let used = ids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
            guard used > 0, used < ids.count else { return nil }
            return Set(ids.prefix(Int(used)).compactMap { capture($0) })
        }.value
    }
}

struct ProcessTerminationTarget: Sendable {
    let identities: [ProcessIdentity?]
    let isSystemCritical: Bool
}

enum ProcessProtection {
    /// macOS'un temel kararlılığı için zorunlu veya XPC/CoreServices tarafından anında yeniden başlatılan / kullanıcıca kapatılamayan sistem süreçleri.
    static let protectedNames: Set<String> = [
        // Çekirdek & Oturum
        "WindowServer", "kernel_task", "launchd", "loginwindow", "Finder", "Dock", "SystemUIServer",
        // Sistem Arayüzü & Menü Çubuğu / Denetim Servisleri
        "Siri", "Siri AI", "SiriNCService", "sirittsd", "siriactionsd", "siriinferenced", "assistantd",
        "ControlCenter", "Denetim Merkezi", "NotificationCenter", "Bildirim Merkezi",
        "WallpaperAgent", "Duvar Kağıdı", "WindowManager", "MenuBarAgent",
        "UniversalControl", "Evrensel Denetim", "System Events", "Sistem Olayları",
        "Spotlight", "CoreServicesUIAgent", "UserNotificationCenter", "UIKitSystem",
        "TextInputMenuAgent", "TextInputSwitcher", "AccessibilityUIServer", "VoiceOver",
        "AirPlayUIAgent", "WiFiAgent", "BluetoothUIServer", "BluetoothUIService", "OSDUIHelper",
        "ScreenSaverEngine", "PassViewer", "Pass Viewer", "AuthorizationPromptService",
        // AppKit / ViewBridge XPC Görünüm Servisleri
        "Open and Save Panel Service", "Aç ve Kaydet Paneli Servisi",
        "com.apple.appkit.xpc.openAndSavePanelService",
        "com.apple.appkit.xpc.VersionsUIHelper",
        "QuickLookUIService", "QuickLookSatellite",
        "ViewBridgeAuxiliary", "ScopedBookmarkAgent", "TrustedUIService",
        // Temel macOS Arka Plan Servisleri
        "runningboardd", "launchservicesd", "talagentd", "logd", "trustd", "syspolicyd",
        "Syspolicyd", "securityd", "cfprefsd", "distnoted", "UserEventAgent", "coreservicesd",
        "mds", "mds_stores", "coreaudiod", "airportd", "bluetoothd", "configd", "powerd", "thermalmonitord"
    ]

    static let protectedBundlePrefixes: [String] = [
        "com.apple.Siri",
        "com.apple.siri.",
        "com.apple.appkit.xpc.",
        "com.apple.quicklook.",
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.loginwindow",
        "com.apple.WindowManager",
        "com.apple.Wallpaper",
        "com.apple.universalcontrol",
        "com.apple.coreservices.uiagent",
        "com.apple.security.",
        "com.apple.ViewBridgeAuxiliary"
    ]

    nonisolated static func isSystemProtected(
        baseName: String,
        displayTitle: String,
        fullPath: String,
        bundlePath: String?,
        bundleID: String? = nil
    ) -> Bool {
        if protectedNames.contains(baseName) || protectedNames.contains(displayTitle) {
            return true
        }
        if let bid = bundleID, !bid.isEmpty {
            if protectedBundlePrefixes.contains(where: { bid == $0 || bid.hasPrefix($0) }) {
                return true
            }
        }
        let lowerTitle = displayTitle.lowercased()
        let lowerBase = baseName.lowercased()
        if lowerTitle.contains("open and save panel")
            || lowerBase.contains("openandsavepanel")
            || lowerTitle == "siri"
            || lowerBase == "siri" {
            return true
        }

        // /System/Library altındaki tüm XPC servisleri (.xpc), uygulama eklentileri (.appex),
        // CoreServices ve PrivateFrameworks yardımcı süreçleri macOS sistem korumalıdır.
        // (/System/Applications altındaki Hesap Makinesi, Notlar, Önizleme vb. normal kullanıcı uygulamaları hariç; Siri özel olarak yakalanır.)
        let checkPaths = [fullPath, bundlePath ?? ""]
        for p in checkPaths where !p.isEmpty {
            if p.hasPrefix("/System/Library/CoreServices/")
                || p.hasPrefix("/System/Library/Frameworks/")
                || p.hasPrefix("/System/Library/PrivateFrameworks/")
                || p.hasPrefix("/System/Library/ExtensionKit/")
                || p.hasPrefix("/System/Library/SystemExtensions/")
                || p.hasPrefix("/System/Applications/Siri.app")
                || p.hasPrefix("/System/Applications/Siri AI.app")
                || p.hasPrefix("/usr/libexec/")
                || p.hasPrefix("/sbin/")
                || p.hasPrefix("/usr/sbin/") {
                return true
            }
            if (p.hasPrefix("/System/") || p.hasPrefix("/Library/Apple/"))
                && (p.contains(".xpc/") || p.hasSuffix(".xpc") || p.contains(".appex/") || p.hasSuffix(".appex")) {
                return true
            }
        }
        return false
    }
}

enum ProcessTerminator {
    private static func allowed(_ item: ProcessIdentity) -> Bool {
        item.pid > 1 && item.pid != getpid() && item.path != Bundle.main.executablePath &&
        !ProcessProtection.isSystemProtected(baseName: item.baseName, displayTitle: item.baseName,
                                             fullPath: item.path, bundlePath: nil)
    }

    // Aynı yolu kullanan önceki süreçler yeni bir KeepAlive örneği değildir.
    private struct RelaunchCheck {
        let before: Set<ProcessIdentity>
        let trackedPaths: [String: Set<uid_t>]

        init(before: Set<ProcessIdentity>, targets: Set<ProcessIdentity>) {
            self.before = before
            trackedPaths = before.intersection(targets).reduce(into: [:]) { paths, item in
                paths[item.path, default: []].insert(item.uid)
            }
        }

        func newPIDs(in after: Set<ProcessIdentity>) -> [pid_t] {
            after.subtracting(before).filter { trackedPaths[$0.path]?.contains($0.uid) == true }.map(\.pid)
        }
    }

    @MainActor
    static func terminate(_ target: ProcessTerminationTarget) async -> ProcessTerminationOutcome {
        guard !target.isSystemCritical else { return .systemProtected }
        let targets = Set(target.identities.compactMap { $0 })
        guard !targets.isEmpty, targets.count == target.identities.count,
              let before = await ProcessIdentity.table(), targets.isSubset(of: before) else {
            return .failed(reason: "Süreç kimliği değişti veya doğrulanamadı. Listeyi yenileyin.")
        }
        guard targets.allSatisfy(allowed) else { return .systemProtected }
        let mine = targets.filter { $0.uid == getuid() && $0.uid != 0 }
        let roots = targets.filter { $0.uid == 0 }
        guard mine.count + roots.count == targets.count else {
            return .failed(reason: "Başka bir kullanıcının süreçlerine müdahale edilmedi.")
        }
        if mine.isEmpty { return .requiresAdmin(rootPIDs: roots.map(\.pid)) }
        let relaunch = RelaunchCheck(before: before, targets: mine)

        for item in mine {
            if let app = NSRunningApplication(processIdentifier: item.pid),
               app.processIdentifier == item.pid, !app.isTerminated, item.current, app.terminate() { continue }
            if item.current { _ = Darwin.kill(item.pid, SIGTERM) }
        }
        for _ in 0..<10 {
            guard mine.contains(where: { $0.current }) else { break }
            if Task.isCancelled { return .failed(reason: "İşlem iptal edildi.") }
            try? await Task.sleep(for: .milliseconds(100))
        }
        var forced = false
        for item in mine {
            guard !Task.isCancelled else { return .failed(reason: "İşlem iptal edildi.") }
            if item.current, Darwin.kill(item.pid, SIGKILL) == 0 { forced = true }
        }
        try? await Task.sleep(for: .milliseconds(900))
        guard let after = await ProcessIdentity.table() else {
            return .failed(reason: "Sonuç doğrulanamadı.")
        }
        guard after.isDisjoint(with: mine) else { return .failed(reason: "Bazı süreçler açık kaldı.") }
        let remaining = roots.intersection(after)
        if !remaining.isEmpty {
            return .appClosedRootDaemonRemains(remainingRootPIDs: remaining.map(\.pid),
                                               daemonNames: Set(remaining.map(\.baseName)).sorted())
        }
        let restarted = relaunch.newPIDs(in: after)
        return restarted.isEmpty ? .terminated(forced: forced) : .relaunchedByKeepAlive(newPIDs: restarted)
    }

    // ps lstart saniye çözünürlüğündedir. Aynı saniyede PID devrini dışlamak için
    // doğum saniyesi bittikten sonra alınan çıktıyı çekirdek kimliğiyle eşleştir.
    private static func adminCommand(for targets: Set<ProcessIdentity>) -> String? {
        var graceful = [String]()
        var forced = [String]()
        for item in targets {
            guard item.uid == 0, allowed(item), item.seconds < UInt64(time(nil)), item.current else { return nil }
            let args = ["-ww", "-p", String(item.pid), "-o", "uid=,lstart=,comm="]
            let result = Shell.run("/usr/bin/env", ["TZ=UTC0", "/bin/ps"] + args)
            let fingerprint = result.output.trimmingCharacters(in: .newlines)
            guard result.status == 0, fingerprint.split(separator: " ").first == "0",
                  !fingerprint.contains("\n"), fingerprint.hasSuffix(" " + item.path), item.current else { return nil }
            let ps = "/bin/ps " + args.joined(separator: " ")
            let expected = Shell.quote(fingerprint)
            graceful.append("""
                current=$(\(ps)) || exit 1
                [ "$current" = \(expected) ] || exit 1
                kill -TERM \(item.pid) || exit 1
                """)
            forced.append("""
                if current=$(\(ps)); then
                    [ "$current" = \(expected) ] || exit 1
                    kill -KILL \(item.pid) || exit 1
                fi
                """)
        }
        return (["export TZ=UTC0 LC_ALL=C"] + graceful + ["/bin/sleep 0.6"] + forced).joined(separator: "\n")
    }

    @MainActor
    static func forceTerminateAsAdmin(identities: [ProcessIdentity], processName: String) async -> (ok: Bool, message: String) {
        let targets = Set(identities)
        guard !targets.isEmpty, let before = await ProcessIdentity.table(), targets.isSubset(of: before),
              let command = await Task.detached(priority: .userInitiated, operation: {
                  adminCommand(for: targets)
              }).value else {
            return (false, "\(processName) için root süreç kimliği doğrulanamadı. Listeyi yenileyin.")
        }
        let relaunch = RelaunchCheck(before: before, targets: targets)
        let res = await Shell.runAsAdminAsync(command)
        if res.cancelled { return (false, "Yönetici izni iptal edildi.") }
        try? await Task.sleep(for: .milliseconds(900))
        guard let after = await ProcessIdentity.table(), after.isDisjoint(with: targets), res.ok else {
            return (false, "\(processName) için işlem tamamlanamadı veya süreç kimliği değişti. \(res.output)")
        }
        let restarted = relaunch.newPIDs(in: after)
        if !restarted.isEmpty {
            return (true, ProcessTerminationOutcome.relaunchedByKeepAlive(newPIDs: restarted).userMessage(for: processName))
        }
        return (true, "✓ \(processName) yönetici izniyle sonlandırıldı.")
    }
}
