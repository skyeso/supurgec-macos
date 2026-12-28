import AppKit
import Darwin

enum ServiceRecommendation: Int {
    case orphaned
    case safeToDisable
    case keepIfUsed
    case optional

    var badgeTitle: String {
        switch self {
        case .orphaned: return "Silinmiş Uygulama Kalıntısı!"
        case .safeToDisable: return "Güvenle Kapatılabilir"
        case .keepIfUsed: return "Kullanıyorsanız Kalsın"
        case .optional: return "İsteğe Bağlı"
        }
    }
}

struct LaunchItem: Identifiable {
    enum Scope: String { case user = "Kullanıcı", global = "Tüm kullanıcılar", daemon = "Sistem servisi" }
    let url: URL
    let label: String
    let program: String
    let scope: Scope
    let isDisabled: Bool?
    let isLoaded: Bool?
    let programIsLocal: Bool

    var domain: String { scope == .daemon ? "system" : "gui/\(getuid())" }
    var serviceName: String { "\(domain)/\(label)" }
    var stateDescription: String {
        let setting = isDisabled.map { $0 ? "devre dışı" : "etkin" } ?? "bilinmiyor"
        let live = isLoaded.map { $0 ? "yüklü" : "yüklü değil" } ?? "doğrulanamadı"
        return "Başlangıç \(setting) · Oturumda \(live)"
    }

    let friendlyTitle: String
    let plainExplanation: String
    let impactNote: String
    let recommendation: ServiceRecommendation
    var icon: NSImage?

    var id: String { url.path }
}

struct ProcessItem: Identifiable {
    let id: String
    let pid: Int32
    let identities: [ProcessIdentity?]
    let name: String
    let subtitle: String
    let bundlePath: String?
    let cpu: Double          // Tüm Mac kapasitesine göre gerçek %0..%100 CPU payı
    let memoryBytes: Int64   // ri_phys_footprint tabanlı gerçek fiziksel bellek ayak izi (Etkinlik Monitörü uyumlu)
    let helperCount: Int
    let isSystemDaemon: Bool
    let isSystemCritical: Bool
    var icon: NSImage?

    var memoryMB: Double { Double(memoryBytes) / (1024.0 * 1024.0) }
}

enum ProcessSortOrder: String, CaseIterable, Identifiable {
    case cpu = "CPU (Çoktan Aza)"
    case memory = "Bellek (Çoktan Aza)"

    var id: String { rawValue }
}

/// Bir çocuk ancak aynı paketten çalışıyorsa ve ebeveyn zinciri canlı
/// uygulamaya ulaşıyorsa onunla birlikte sonlandırılabilir.
struct ProcessOwnership {
    private let apps: [pid_t: OptimizationModel.RunningAppMeta]
    private var processes: [pid_t: (identity: ProcessIdentity, parent: pid_t)] = [:]

    init(apps: [OptimizationModel.RunningAppMeta], rows: [(ProcessIdentity?, pid_t)]) {
        self.apps = Dictionary(apps.filter { $0.pid > 0 }.map { ($0.pid, $0) },
                               uniquingKeysWith: { first, _ in first })
        for (identity, parent) in rows {
            if let identity { processes[identity.pid] = (identity, parent) }
        }
    }

    func owner(of identity: ProcessIdentity?) -> (app: OptimizationModel.RunningAppMeta, key: String)? {
        guard let identity, let path = identity.applicationPath else { return nil }
        var seen = Set<pid_t>()
        var pid = identity.pid
        while seen.insert(pid).inserted, let row = processes[pid], row.identity.applicationPath == path {
            guard row.identity.uid == getuid() || row.identity.uid == 0 else { return nil }
            if let app = apps[pid], app.bundlePath == path {
                return (app, "app:" + row.identity.key)
            }
            pid = row.parent
        }
        return nil
    }
}

/// Gerçek zaman aralıklı (delta cputime) süreç CPU ölçer — ps'nin hatalı anlık %cpu zıplamalarını ortadan kaldırır.
actor ProcessSampler {
    static let shared = ProcessSampler()

    struct RawProc {
        let pid: Int32
        let ppid: Int32
        let identity: ProcessIdentity?
        var key: String { identity?.key ?? "unknown:\(pid)" }
        let rssKB: Double
        let cpuSeconds: Double
        let fullPath: String
    }

    private var previous: (byIdentity: [String: Double], at: Date)?
    private var smoothedAppCPU: [String: Double] = [:]

    func sampleGrouped(
        runningApps: [OptimizationModel.RunningAppMeta],
        forceFreshWindow: Bool,
        memoryOnly: Bool = false
    ) async -> [ProcessItem] {
        let now1 = Date()
        let snap1 = await Self.readProcessTable(memoryOnly: memoryOnly)
        guard !Task.isCancelled, !snap1.isEmpty else { return [] }

        let baseMap: [String: Double]
        let elapsed: Double
        let endSnap: [RawProc]

        if memoryOnly {
            // RAM anlık bir değer. İkinci bir ps çağrısı veya CPU aralığı gerekmez.
            baseMap = [:]
            elapsed = 1
            endSnap = snap1
        } else if !forceFreshWindow,
           let prev = previous,
           now1.timeIntervalSince(prev.at) >= 0.8,
           now1.timeIntervalSince(prev.at) <= 10.0 {
            baseMap = prev.byIdentity
            elapsed = now1.timeIntervalSince(prev.at)
            endSnap = snap1
            previous = (Dictionary(snap1.map { ($0.key, $0.cpuSeconds) }, uniquingKeysWith: { _, last in last }), now1)
        } else {
            // İlk ölçüm veya elle "Yenile": gerçek 550ms zaman farkı üzerinden net CPU tüketimi ölç!
            let dict1 = Dictionary(snap1.map { ($0.key, $0.cpuSeconds) }, uniquingKeysWith: { _, last in last })
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return [] }
            let now2 = Date()
            let snap2 = await Self.readProcessTable()
            guard !Task.isCancelled, !snap2.isEmpty else { return [] }
            baseMap = dict1
            elapsed = max(0.25, now2.timeIntervalSince(now1))
            endSnap = snap2
            previous = (Dictionary(snap2.map { ($0.key, $0.cpuSeconds) }, uniquingKeysWith: { _, last in last }), now2)
        }

        let coreCount = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))

        let ownership = ProcessOwnership(apps: runningApps, rows: endSnap.map { ($0.identity, $0.ppid) })

        struct Bucket {
            let rootPID: Int32
            var identities: [ProcessIdentity?]
            var name: String
            let appBundlePath: String?
            var deltaCPUSec: Double
            var memBytes: Int64
            var isSystemDaemon: Bool
            var isCritical: Bool
        }

        let noisyBackgroundAgents: Set<String> = [
            "talagentd", "launchservicesd", "logd", "UniversalControl", "Evrensel Denetim",
            "NotificationCenter", "Bildirim Merkezi", "ControlCenter", "Denetim Merkezi",
            "System Events", "Sistem Olayları", "WindowManager", "MenuBarAgent", "airportd", "runningboardd",
            "Siri", "SiriNCService", "Open and Save Panel Service", "com.apple.appkit.xpc.openAndSavePanelService"
        ]
        let friendlySystemNames: [String: (title: String, desc: String)] = [
            "WindowServer": ("WindowServer (Ekran Çizim Sistemi)", "macOS pencere ve ekran birleştirme motoru"),
            "mds_stores": ("Spotlight İndeksleme", "Dosya aramaları için diski indeksleyen sistem servisi"),
            "mds": ("Spotlight Arama Motoru", "macOS Spotlight arka plan servisi"),
            "coreaudiod": ("CoreAudio (Ses Sistemi)", "Hoparlör ve mikrofon ses akışı servisi"),
            "backupd": ("Time Machine Yedekleme", "macOS yedekleme servisi"),
        ]

        let myPID = ProcessInfo.processInfo.processIdentifier
        var buckets: [String: Bucket] = [:]

        for proc in endSnap where proc.pid != myPID {
            guard !Task.isCancelled else { return [] }
            let baseName = (proc.fullPath as NSString).lastPathComponent
            if baseName == "ps" { continue }

            // Yalnızca önceki örnekte de var olan PID'nin gerçek harcadığı CPU saniyesini al
            let dSec: Double
            if let oldSec = baseMap[proc.key] {
                dSec = max(0, proc.cpuSeconds - oldSec)
            } else {
                dSec = 0
            }

            let owner = ownership.owner(of: proc.identity)
            let groupKey = owner?.key ?? proc.key
            var displayTitle = owner?.app.name ?? baseName
            let bundlePath = owner?.app.bundlePath ?? proc.identity?.applicationPath
            let matchedBundleID = owner?.app.bundleID
            let leaderPID = owner?.app.pid ?? proc.pid
            var isSysDaemon = proc.fullPath.hasPrefix("/System/")
                || proc.fullPath.hasPrefix("/usr/libexec/")
                || proc.fullPath.hasPrefix("/usr/sbin/")
                || proc.fullPath.hasPrefix("/sbin/")

            if noisyBackgroundAgents.contains(baseName) || noisyBackgroundAgents.contains(displayTitle) {
                isSysDaemon = true
            }
            if displayTitle == "Finder" {
                isSysDaemon = false
            }

            let isCrit = ProcessProtection.isSystemProtected(
                baseName: baseName,
                displayTitle: displayTitle,
                fullPath: proc.fullPath,
                bundlePath: bundlePath,
                bundleID: matchedBundleID
            )
            if let sysInfo = friendlySystemNames[baseName] {
                displayTitle = sysInfo.title
                isSysDaemon = true
            }

            // Etkinlik Monitörü ve Bellek Merkezi ile birebir aynı ri_phys_footprint metriği (root süreçler için rss yedeği)
            var physBytes = Int64(proc.rssKB * 1024.0)
            var ri = rusage_info_v4()
            let rRes = withUnsafeMutablePointer(to: &ri) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reb in
                    proc_pid_rusage(proc.pid, RUSAGE_INFO_V4, reb)
                }
            }
            if rRes == 0 && ri.ri_phys_footprint > 0 {
                physBytes = Int64(ri.ri_phys_footprint)
            }

            if var existing = buckets[groupKey] {
                existing.identities.append(proc.identity)
                existing.deltaCPUSec += dSec
                existing.memBytes += physBytes
                if isCrit { existing.isCritical = true }
                buckets[groupKey] = existing
            } else {
                buckets[groupKey] = Bucket(
                    rootPID: leaderPID,
                    identities: [proc.identity],
                    name: displayTitle,
                    appBundlePath: bundlePath,
                    deltaCPUSec: dSec,
                    memBytes: physBytes,
                    isSystemDaemon: isSysDaemon,
                    isCritical: isCrit
                )
            }
        }

        var nextSmoothed: [String: Double] = [:]
        var result: [ProcessItem] = []

        for (groupKey, b) in buckets {
            // Tüm çekirdeklerin toplam kapasitesine (%0 - %100) oranla gerçek CPU yüzdesi!
            let rawMacPercent = min(100.0, (b.deltaCPUSec / (elapsed * coreCount)) * 100.0)
            let finalCPU: Double
            if !memoryOnly, !forceFreshWindow, let prev = smoothedAppCPU[groupKey] {
                finalCPU = rawMacPercent * 0.45 + prev * 0.55
            } else {
                finalCPU = rawMacPercent
            }
            if !memoryOnly { nextSmoothed[groupKey] = finalCPU }

            let memMB = Double(b.memBytes) / (1024.0 * 1024.0)
            // Kararlı bellek eşiği: boşta bekleyen uygulamaların %0.05 CPU sınırında listeye girip çıkarak
            // satır sayısını ve sıralamayı titretmesini önler.
            if memMB < 15 && finalCPU < 0.25 { continue }

            let subtitle: String
            if let sysMatch = friendlySystemNames.first(where: { b.name == $0.value.title }) {
                subtitle = sysMatch.value.desc
            } else if b.identities.count > 1 {
                subtitle = "Ana uygulama + \(b.identities.count - 1) alt süreç toplamı"
            } else if b.isSystemDaemon {
                subtitle = "macOS arka plan servisi"
            } else {
                subtitle = "Çalışan uygulama · PID \(b.rootPID)"
            }

            result.append(ProcessItem(
                id: groupKey,
                pid: b.rootPID,
                identities: b.identities,
                name: b.name,
                subtitle: subtitle,
                bundlePath: b.appBundlePath,
                cpu: finalCPU,
                memoryBytes: b.memBytes,
                helperCount: b.identities.count,
                isSystemDaemon: b.isSystemDaemon,
                isSystemCritical: b.isCritical,
                icon: nil
            ))
        }

        smoothedAppCPU = nextSmoothed
        return result
    }

    private static func readProcessTable(memoryOnly: Bool = false) async -> [RawProc] {
        let result = await Shell.runCancellable("/bin/ps", ["-axo", "pid=,ppid=,rss=,time=,comm="])
        guard result.status == 0, !Task.isCancelled else { return [] }
        let out = result.output
        var list: [RawProc] = []
        list.reserveCapacity(256)

        for line in out.split(separator: "\n") {
            guard !Task.isCancelled else { return [] }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard parts.count == 5,
                  let pid = Int32(parts[0]), pid > 0,
                  let ppid = Int32(parts[1]) else { continue }
            let rss = Double(parts[2]) ?? 0
            let cpuSec = memoryOnly ? 0 : parseCPUTime(parts[3])
            let identity = ProcessIdentity.capture(pid)
            list.append(RawProc(pid: pid, ppid: ppid, identity: identity, rssKB: rss, cpuSeconds: cpuSec,
                                fullPath: identity?.path ?? String(parts[4])))
        }
        return list
    }

    /// BSD ps 'time=' biçimini (MM:SS.cc veya HH:MM:SS.cc) saniyeye çevirir.
    private static func parseCPUTime(_ s: Substring) -> Double {
        let clean = s.replacingOccurrences(of: ",", with: ".")
        let colonParts = clean.split(separator: ":")
        if colonParts.count == 2 {
            let mins = Double(colonParts[0]) ?? 0
            let secs = Double(colonParts[1]) ?? 0
            return mins * 60.0 + secs
        } else if colonParts.count == 3 {
            let hours = Double(colonParts[0]) ?? 0
            let mins = Double(colonParts[1]) ?? 0
            let secs = Double(colonParts[2]) ?? 0
            return hours * 3600.0 + mins * 60.0 + secs
        }
        return Double(clean) ?? 0
    }
}

@MainActor
final class OptimizationModel: ObservableObject {
    @Published var loginItems: [String] = []
    @Published var loginItemsError: String?
    @Published var launchAgents: [LaunchItem] = []
    @Published var processes: [ProcessItem] = []
    @Published var sortOrder: ProcessSortOrder = .cpu
    @Published var showSystemProcesses = false
    @Published var refreshingProcesses = false
    @Published var terminatingProcessIDs: Set<String> = []
    @Published var pendingAdminKill: (name: String, identities: [ProcessIdentity])?
    @Published var message: String?

    enum Source { case agents, processes, login }
    @Published private var requests: [Source: Task<Void, Never>] = [:]
    @Published private(set) var loaded: Set<Source> = []
    @Published private(set) var changingService: String?
    var isRefreshing: Bool { refreshingProcesses || isLoading(.agents) || isLoading(.login) }

    func isLoading(_ source: Source) -> Bool { requests[source] != nil }

    func loadMissingSources() {
        if !loaded.contains(.agents) { refreshLaunchAgents() }
        if !loaded.contains(.processes) { refreshProcesses() }
        if !loaded.contains(.login) { refreshLoginItems() }
    }

    private func load(_ source: Source, operation: @escaping @MainActor () async -> Void) async {
        if let task = requests[source] {
            await task.value
            return
        }
        let task = Task { @MainActor in
            await operation()
            if source == .login && loginItemsError != nil {
                loaded.remove(.login)
            } else {
                loaded.insert(source)
            }
            requests[source] = nil
        }
        requests[source] = task
        await task.value
    }

    func refreshAnalysisAsync() async {
        async let agents: Void = refreshLaunchAgentsAsync()
        async let processes: Void = refreshProcessesAsync(manual: true)
        _ = await (agents, processes)
    }

    private var iconCache: [String: NSImage] = [:]

    struct RunningAppMeta: Sendable {
        let pid: Int32
        let name: String
        let bundlePath: String?
        let bundleID: String?
    }

    var sortedProcesses: [ProcessItem] {
        let base = processes.filter { proc in
            if showSystemProcesses { return true }
            // Kullanıcı uygulamalarını her zaman göster; sistem servislerini yalnızca ciddi yük (%2.5+ CPU veya 300MB+ RAM) varsa göster
            return !proc.isSystemDaemon || proc.cpu >= 2.5 || proc.memoryMB >= 300
        }
        return Array(base.sorted {
            if sortOrder == .cpu && $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
            if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
            if $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
            return $0.id < $1.id
        }.prefix(25))
    }

    func refresh(manual: Bool = false) {
        refreshLaunchAgents()
        refreshProcesses(manual: manual)
        refreshLoginItems()
    }

    func refreshLaunchAgents() {
        Task {
            await refreshLaunchAgentsAsync()
        }
    }

    func refreshLaunchAgentsAsync() async {
        await load(.agents) { await self.scanAgents() }
    }

    private func scanAgents() async {
        SystemMonitor.shared.beginTask("Optimizasyon: Başlangıç servisleri taranıyor…")
        let found = await Task.detached(priority: .userInitiated) { Self.scanLaunchAgents() }.value
        self.launchAgents = found.map { item in
            var copy = item
            if item.programIsLocal { copy.icon = Self.resolveIcon(forProgramPath: item.program) }
            return copy
        }
        SystemMonitor.shared.endTask()
    }

    func refreshProcesses(manual: Bool = false) {
        Task {
            await refreshProcessesAsync(manual: manual)
        }
    }

    func refreshProcessesAsync(manual: Bool = false) async {
        if manual, let current = requests[.processes] { await current.value }
        await load(.processes) { await self.sampleProcesses(manual: manual) }
    }

    private func sampleProcesses(manual: Bool) async {
        // Yalnızca kullanıcı elle "Yenile" dediğinde veya liste ilk kez dolarken spinner göster!
        if manual || processes.isEmpty {
            refreshingProcesses = true
        }
        if manual {
            SystemMonitor.shared.beginTask("Optimizasyon: Uygulama CPU yükleri ölçülüyor…")
        }
        let runningMap = Self.buildRunningAppsMap()
        let items = await ProcessSampler.shared.sampleGrouped(
            runningApps: runningMap,
            forceFreshWindow: manual
        )
        self.processes = items.map { item in
            var copy = item
            if let bp = item.bundlePath {
                if let cached = self.iconCache[bp] {
                    copy.icon = cached
                } else {
                    let img = NSWorkspace.shared.icon(forFile: bp)
                    self.iconCache[bp] = img
                    copy.icon = img
                }
            }
            return copy
        }
        if self.refreshingProcesses {
            self.refreshingProcesses = false
        }
        if manual {
            SystemMonitor.shared.endTask("✓ İşlemci analizi güncellendi")
        }
    }

    func refreshLoginItems() {
        Task {
            await refreshLoginItemsAsync()
        }
    }

    func refreshLoginItemsAsync() async {
        await load(.login) { await self.scanLoginItems() }
    }

    private func scanLoginItems() async {
        let out = await Shell.appleScriptAsync("""
            use framework "Foundation"
            use scripting additions
            tell application "System Events" to set itemNames to name of every login item
            set jsonData to current application's NSJSONSerialization's dataWithJSONObject:itemNames options:0 |error|:(missing value)
            return (current application's NSString's alloc()'s initWithData:jsonData encoding:4) as text
            """)
        if let err = out.errorMessage {
            loginItemsError = "Giriş öğeleri okunamadı. Süpürgeç'e Sistem Ayarları › Gizlilik ve Güvenlik › Otomasyon bölümünden System Events izni verin. (\(err))"
            loginItems = []
            return
        }
        do {
            loginItems = try JSONDecoder().decode([String].self, from: Data((out.stringValue ?? "").utf8))
            loginItemsError = nil
        } catch {
            loginItems = []
            loginItemsError = "Giriş öğesi listesi çözümlenemedi. \(error.localizedDescription)"
        }
    }

    func removeLoginItem(_ name: String) {
        Task {
            let out = await Shell.appleScriptAsync("""
                on run argv
                    set itemName to item 1 of argv
                    tell application "System Events" to delete login item itemName
                end run
                """, arguments: [name])
            self.message = out.errorMessage == nil
                ? "\(name) giriş öğelerinden kaldırıldı."
                : "Kaldırılamadı: \(out.errorMessage!)"
            await self.requests[.login]?.value
            await self.refreshLoginItemsAsync()
        }
    }

    func disable(_ item: LaunchItem) { changeService(item, enabled: false) }
    func enable(_ item: LaunchItem) { changeService(item, enabled: true) }

    private func changeService(_ item: LaunchItem, enabled: Bool) {
        guard changingService == nil else { return }
        changingService = item.id
        Task {
            defer { changingService = nil }
            let result = await Self.applyServiceChange(item, enabled: enabled)
            await requests[.agents]?.value
            await refreshLaunchAgentsAsync()
            guard let current = launchAgents.first(where: { $0.id == item.id && $0.label == item.label }) else {
                message = "\(item.friendlyTitle) durumu doğrulanamadı. \(result ?? "")"
                return
            }
            let settingOK = current.isDisabled == !enabled
            let liveOK = current.isLoaded == enabled
            if result == nil && settingOK && liveOK {
                message = "\(item.friendlyTitle) \(enabled ? "etkinleştirildi" : "devre dışı bırakıldı")."
            } else {
                let summary = settingOK != liveOK ? "Kısmi sonuç" : "İşlem doğrulanamadı"
                message = "\(summary) · \(item.friendlyTitle) · \(current.stateDescription). \(result ?? "")"
            }
        }
    }

    // Önce kalıcı ayar, ardından gerekliyse canlı kayıt. Bir adım başarısızsa
    // sonraki komutun başarılı olması önceki hatayı gizleyemez.
    nonisolated private static func applyServiceChange(_ item: LaunchItem, enabled: Bool) async -> String? {
        guard let plist = NSDictionary(contentsOf: item.url), plist["Label"] as? String == item.label,
              !item.label.isEmpty, !item.label.contains("/"), !item.label.contains("\0") else {
            return "Servis kimliği değişti veya doğrulanamadı."
        }
        let setting = [enabled ? "enable" : "disable", item.serviceName]
        let live = enabled ? ["bootstrap", item.domain, item.url.path] : ["bootout", item.serviceName]
        let loaded = liveState(item.serviceName)
        let steps = loaded == enabled ? [setting] : [setting, live]
        var pending = steps[...]
        if item.scope != .daemon {
            while let args = pending.first {
                let result = Shell.run("/bin/launchctl", args)
                guard result.status == 0 else {
                    if item.scope == .global && (result.output.contains("not permitted") || result.output.contains("Permission denied")) {
                        break
                    }
                    return "\(args[0]) (\(result.status)) · \(result.output)"
                }
                pending = pending.dropFirst()
            }
        }
        guard !pending.isEmpty else { return nil }
        let command = pending.map { args in
            let invocation = "/bin/launchctl " + args.map(Shell.quote).joined(separator: " ")
            return "\(invocation) || { rc=$?; echo '\(args[0])' \"$rc\" >&2; exit \"$rc\"; }"
        }.joined(separator: "\n")
        let result = await Shell.runAsAdminAsync(command)
        if result.cancelled { return "Yönetici izni iptal edildi." }
        return result.ok ? nil : result.output
    }

    nonisolated private static func liveState(_ service: String) -> Bool? {
        let result = Shell.run("/bin/launchctl", ["print", service])
        if result.status == 0 { return true }
        if result.output.contains("Could not find service") { return false }
        return nil
    }

    // Yalnızca bilinen yerel köklerde ve okunabilir bir üst dizin altında
    // doğrulanmış ENOENT kalıntı sayılır. Harici ve ağ yollarını sorgulama.
    nonisolated private static func programExistsLocally(_ path: String) -> Bool? {
        let home = FileUtils.home.path
        let roots = ["/Applications", "/Library", "/usr/local", "/opt", "/System", "/usr/bin", "/usr/sbin"]
            + (home.hasPrefix("/Users/") ? [home] : [])
        guard let root = roots.first(where: { path.hasPrefix($0 + "/") }),
              !path.contains("\0"), !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        var parent = URL(fileURLWithPath: "/", isDirectory: true)
        for part in path.split(separator: "/") {
            let url = parent.appendingPathComponent(String(part), isDirectory: true)
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                guard errno == ENOENT, parent.path == root || parent.path.hasPrefix(root + "/"),
                      (try? parent.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
                      access(parent.path, R_OK | X_OK) == 0 else { return nil }
                return false
            }
            guard (info.st_mode & S_IFMT) != S_IFLNK else { return nil }
            parent = url
        }
        return (try? parent.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true ? true : nil
    }

    func kill(_ p: ProcessItem) {
        if p.isSystemCritical {
            message = "\(p.name) macOS'un çalışması için zorunlu bir sistem sürecidir; kapatılamaz."
            return
        }
        guard !terminatingProcessIDs.contains(p.id) else { return }
        terminatingProcessIDs.insert(p.id)
        pendingAdminKill = nil

        let target = ProcessTerminationTarget(
            identities: p.identities,
            isSystemCritical: p.isSystemCritical
        )

        Task {
            let outcome = await ProcessTerminator.terminate(target)
            self.terminatingProcessIDs.remove(p.id)
            self.message = outcome.userMessage(for: p.name)

            let adminPIDs = outcome.adminTargetPIDs
            if !adminPIDs.isEmpty {
                let roots = p.identities.compactMap { $0 }.filter { $0.uid == 0 && adminPIDs.contains($0.pid) }
                self.pendingAdminKill = (name: p.name, identities: roots)
            }

            if outcome.didCloseUserProcesses {
                // Kapatılan kullanıcı uygulamasını listeden anında düşür; arka planda güncel tabloyu hemen yenile
                self.processes.removeAll { $0.id == p.id }
            }
            self.refreshProcesses(manual: true)
            SystemMonitor.shared.updateFull()
        }
    }

    func confirmAdminKill() {
        guard let pending = pendingAdminKill else { return }
        pendingAdminKill = nil
        Task {
            let res = await ProcessTerminator.forceTerminateAsAdmin(identities: pending.identities, processName: pending.name)
            self.message = res.message
            if res.ok {
                let killedSet = Set(pending.identities)
                self.processes.removeAll { item in
                    item.identities.allSatisfy { $0.map(killedSet.contains) == true }
                }
            }
            self.refreshProcesses(manual: true)
            SystemMonitor.shared.updateFull()
        }
    }

    nonisolated static func buildRunningAppsMap() -> [RunningAppMeta] {
        var seen = Set<pid_t>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard pid > 0, !app.isTerminated,
                  let name = app.localizedName, !name.isEmpty,
                  seen.insert(pid).inserted else { return nil }
            return RunningAppMeta(
                pid: pid,
                name: name,
                bundlePath: app.bundleURL?.path,
                bundleID: app.bundleIdentifier
            )
        }
    }

    private static func resolveIcon(forProgramPath program: String) -> NSImage? {
        if let appRange = program.range(of: ".app") {
            let appPath = String(program[..<appRange.upperBound])
            if FileManager.default.fileExists(atPath: appPath) {
                return NSWorkspace.shared.icon(forFile: appPath)
            }
        }
        if !program.isEmpty && FileManager.default.fileExists(atPath: program) {
            return NSWorkspace.shared.icon(forFile: program)
        }
        return nil
    }

    // MARK: - İnsan Diliyle Servis Açıklama Motoru

    /// `launchctl print-disabled` çıktısını ayrıştırarak açıkça devre dışı (`disabled`/`true`) veya etkin (`enabled`/`false`) etiketleri döndürür.
    nonisolated private static func readLaunchdOverrides(domain: String) -> [String: Bool]? {
        let result = Shell.run("/bin/launchctl", ["print-disabled", domain])
        guard result.status == 0, result.output.contains("{"), result.output.contains("}") else { return nil }
        let out = result.output
        var map: [String: Bool] = [:]
        for line in out.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let arrowRange = trimmed.range(of: "=>") else { continue }
            var keyPart = trimmed[..<arrowRange.lowerBound].trimmingCharacters(in: .whitespaces)
            if keyPart.hasPrefix("\"") && keyPart.hasSuffix("\"") && keyPart.count >= 2 {
                keyPart = String(keyPart.dropFirst().dropLast())
            }
            let valPart = trimmed[arrowRange.upperBound...].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;"))).lowercased()
            if valPart == "disabled" || valPart == "true" {
                map[keyPart] = true
            } else if valPart == "enabled" || valPart == "false" {
                map[keyPart] = false
            } else {
                return nil
            }
        }
        return map
    }

    nonisolated static func scanLaunchAgents() -> [LaunchItem] {
        let uid = getuid()
        let guiOverrides = readLaunchdOverrides(domain: "gui/\(uid)")
        let userOverrides = readLaunchdOverrides(domain: "user/\(uid)")
        let systemOverrides = readLaunchdOverrides(domain: "system")

        let dirs: [(URL, LaunchItem.Scope)] = [
            (FileUtils.library.appendingPathComponent("LaunchAgents"), .user),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .global),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .daemon),
        ]
        var items: [LaunchItem] = []
        for (dir, scope) in dirs {
            for u in FileUtils.children(of: dir) where u.pathExtension == "plist" {
                guard let dict = NSDictionary(contentsOf: u) as? [String: Any],
                      let label = dict["Label"] as? String, !label.isEmpty,
                      !label.contains("/"), !label.contains("\0") else { continue }
                let program = dict["Program"] as? String ?? (dict["ProgramArguments"] as? [String])?.first ?? ""
                let plistDisabled = (dict["Disabled"] as? Bool) == true

                let isDisabled: Bool?
                if scope == .daemon {
                    isDisabled = systemOverrides.map { $0[label] ?? plistDisabled }
                } else {
                    isDisabled = guiOverrides.map { $0[label] ?? userOverrides?[label] ?? plistDisabled }
                }
                let domain = scope == .daemon ? "system" : "gui/\(uid)"
                let loaded = liveState("\(domain)/\(label)")
                let exists = programExistsLocally(program)
                let isOrphan = exists == false
                let info = describeService(label: label, program: program, scope: scope, isOrphan: isOrphan)
                items.append(LaunchItem(
                    url: u,
                    label: label,
                    program: program,
                    scope: scope,
                    isDisabled: isDisabled,
                    isLoaded: loaded,
                    programIsLocal: exists == true,
                    friendlyTitle: info.title,
                    plainExplanation: info.explanation,
                    impactNote: info.impact,
                    recommendation: info.rec,
                    icon: nil
                ))
            }
        }
        return items.sorted { a, b in
            let aRank = a.isDisabled.map { $0 ? 1 : 0 } ?? 2
            let bRank = b.isDisabled.map { $0 ? 1 : 0 } ?? 2
            if aRank != bRank { return aRank < bRank }
            if a.recommendation != b.recommendation {
                return a.recommendation.rawValue < b.recommendation.rawValue
            }
            return a.friendlyTitle.localizedCaseInsensitiveCompare(b.friendlyTitle) == .orderedAscending
        }
    }

    nonisolated private static func describeService(
        label: String,
        program: String,
        scope: LaunchItem.Scope,
        isOrphan: Bool = false
    ) -> (title: String, explanation: String, impact: String, rec: ServiceRecommendation) {
        if isOrphan {
            let orphanApp = extractAppName(from: program) ?? prettifyLabel(label)
            return (
                "\(orphanApp) — Artık (Yetim) Servis Kaydı",
                "Bu servisin işaret ettiği uygulama (\(program)) bilgisayarınızdan silinmiş ama servis dosyası geride kalmış.",
                "Sistem Ayarları › Oturum Açma Öğeleri'nde boşuna görünmemesi için hemen kaldırabilirsiniz.",
                .orphaned
            )
        }
        let l = label.lowercased()
        let p = program.lowercased()

        if l.contains("com.eso.supurgec") {
            return (
                "Süpürgeç Üst Bar Başlatıcısı",
                "Bilgisayarınız açıldığında Süpürgeç'in ana pencereyi açmadan yalnızca üst menü çubuğunda sessizce başlamasını sağlar.",
                "Üst bardaki göstergenin her açılışta otomatik gelmesi için açık bırakın (Ayarlar sekmesinden de yönetebilirsiniz).",
                .keepIfUsed
            )
        }
        if l.contains("google.keystone") || l.contains("googleupdater") || p.contains("googleupdater") {
            return (
                "Google Arka Plan Güncelleyicisi",
                "Chrome ve diğer Google uygulamalarını siz kullanmasanız bile arka planda sürekli kontrol edip günceller.",
                "Kapatırsanız Chrome bozulmaz; güncellemeleri yalnızca Chrome açıkken kontrol eder.",
                .safeToDisable
            )
        }
        if l.contains("logirightsight") || p.contains("logirightsight") {
            return (
                "Logitech Kamera Otomatik Kadraj (RightSight)",
                "Harici Logitech web kameranız varsa görüntülü görüşmelerde yüzünüzü ortalamaya yarar.",
                "Logitech web kamerası kullanmıyorsanız güvenle kapatabilirsiniz.",
                .safeToDisable
            )
        }
        if l.contains("logi") || p.contains("logioptions") || p.contains("logitech") {
            return (
                "Logitech Fare ve Klavye Servisi (Logi Options+)",
                "Logitech fare ve klavyenizin özel tuş atamalarını, DPI hızını ve akıcı kaydırma ayarlarını çalıştırır.",
                "Logitech fare veya klavye kullanıyorsanız kapatmayın; özel tuş ayarlarınız devre dışı kalır.",
                .keepIfUsed
            )
        }
        if l.contains("cloudflare") || l.contains("warp") || p.contains("cloudflare") {
            if l.contains("updater") || p.contains("updater") {
                return (
                    "Cloudflare WARP Otomatik Güncelleyici",
                    "Cloudflare WARP uygulamasının arka planda yeni sürüm kontrolü yapmasını sağlar.",
                    "Kapatırsanız WARP çalışmaya devam eder, yalnızca otomatik güncelleme kapanır.",
                    .safeToDisable
                )
            }
            return (
                "Cloudflare WARP / 1.1.1.1 Ağ Servisi",
                "Cloudflare WARP VPN ve şifreli DNS bağlantısını kuran ana sistem servisidir.",
                "WARP kullanıyorsanız kapatmayın; kapatırsanız WARP internete bağlanamaz.",
                .keepIfUsed
            )
        }
        if l.contains("adobe") || p.contains("adobe") {
            if l.contains("ags") || l.contains("genuine") {
                return (
                    "Adobe Lisans Doğrulama Servisi",
                    "Arka planda Adobe lisans kontrolü yapan ek servistir.",
                    "Kapatılması günlük Mac kullanımınızı hızlandırır.",
                    .safeToDisable
                )
            }
            return (
                "Adobe Creative Cloud Arka Plan Servisi",
                "Adobe uygulamalarının senkronizasyon ve güncelleme işlemlerini yürütür.",
                "Adobe programlarını sık kullanmıyorsanız başlangıçtan kaldırabilirsiniz.",
                .safeToDisable
            )
        }
        if l.contains("microsoft.update") || p.contains("microsoft autoupdate") {
            return (
                "Microsoft Office Otomatik Güncelleyici",
                "Word, Excel ve diğer Office uygulamaları için arka planda güncelleme arar.",
                "Kapatırsanız Office uygulamaları normal çalışır; güncellemeleri elle kontrol edebilirsiniz.",
                .safeToDisable
            )
        }
        if l.contains("valvesoftware.steam") || p.contains("steam") {
            return (
                "Steam Başlangıç Yardımcısı",
                "Steam'in Mac açılışında arka planda hazır beklemesini sağlar.",
                "Oyun oynamadığınız zamanlarda RAM harcamaması için güvenle kapatabilirsiniz.",
                .safeToDisable
            )
        }
        if l.contains("spotify") {
            return (
                "Spotify Başlangıç Servisi",
                "Mac açıldığında Spotify'ı otomatik başlatır.",
                "Kapatırsanız Spotify yalnızca siz tıkladığınızda açılır.",
                .safeToDisable
            )
        }
        if l.contains("zoom") || p.contains("zoom.us") {
            return (
                "Zoom Arka Plan Servisi",
                "Zoom toplantı bağlantılarının hızlı açılması ve güncellemeler için arka planda bekler.",
                "Kapatırsanız Zoom'u normal şekilde açıp kullanmaya devam edebilirsiniz.",
                .safeToDisable
            )
        }
        if l.contains("docker") || p.contains("docker") {
            return (
                "Docker Arka Plan Servisi",
                "Docker konteyner motorunun sistem servisini çalıştırır.",
                "Docker geliştirme yapıyorsanız kalsın; kullanmıyorsanız kapatabilirsiniz.",
                .keepIfUsed
            )
        }

        let appName = extractAppName(from: program) ?? prettifyLabel(label)
        if l.contains("update") || p.contains("update") {
            return (
                "\(appName) — Otomatik Güncelleyici",
                "\(appName) uygulaması için arka planda düzenli yeni sürüm kontrolü yapar.",
                "Kapatırsanız uygulamanın kendisi silinmez veya bozulmaz; yalnızca arka plan güncelleyicisi durur.",
                .safeToDisable
            )
        }
        if l.contains("crash") || p.contains("crash") || l.contains("diagnostic") {
            return (
                "\(appName) — Hata Raporlayıcı",
                "\(appName) çöktüğünde geliştiriciye tanılama raporu gönderen arka plan servisidir.",
                "Güvenle kapatabilirsiniz; uygulamanın çalışmasını etkilemez.",
                .safeToDisable
            )
        }
        if scope == .daemon {
            return (
                "\(appName) — Sistem Arka Plan Servisi",
                "\(appName) uygulamasının Mac açılışında yönetici yetkisiyle başlattığı yardımcı servistir.",
                "Bu uygulamayı aktif kullanıyorsanız açık bırakın; artık kullanmıyorsanız kapatabilirsiniz.",
                .keepIfUsed
            )
        }
        return (
            "\(appName) — Başlangıç Yardımcısı",
            "\(appName) uygulamasının oturum açılışında arka planda otomatik başlamasını sağlar.",
            "Uygulamanın kendi kendine açılmasını istemiyorsanız devre dışı bırakabilirsiniz.",
            .optional
        )
    }

    nonisolated private static func extractAppName(from path: String) -> String? {
        if let r = path.range(of: ".app") {
            let prefix = String(path[..<r.lowerBound])
            let last = (prefix as NSString).lastPathComponent
            if !last.isEmpty { return last }
        }
        let comps = path.split(separator: "/")
        if let appSupportIdx = comps.firstIndex(of: "Application Support"), appSupportIdx + 1 < comps.count {
            return String(comps[appSupportIdx + 1]).replacingOccurrences(of: ".localized", with: "")
        }
        return nil
    }

    nonisolated private static func prettifyLabel(_ label: String) -> String {
        let parts = label.split(separator: ".").map(String.init)
        let filtered = parts.filter { !["com", "org", "net", "io", "app", "macos", "agent", "daemon", "helper", "xpcservice"].contains($0.lowercased()) }
        if let best = filtered.first {
            return best.prefix(1).uppercased() + best.dropFirst()
        }
        return label
    }
}
