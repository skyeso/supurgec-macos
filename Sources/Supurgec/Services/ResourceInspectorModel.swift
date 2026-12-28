import Foundation
import AppKit
import Darwin

// MARK: - Süreç ve Alt Süreç Veri Modelleri

struct SingleProcessEntry: Identifiable, Sendable {
    let pid: Int32
    let identity: ProcessIdentity?
    let ppid: Int32
    let uid: uid_t
    let name: String
    let fullPath: String
    let bundlePath: String?
    let cpuPercent: Double
    let cpuTotalSeconds: Double
    let memoryBytes: Int64
    let diskReadBytes: UInt64
    let diskWriteBytes: UInt64
    let isSystem: Bool
    let isCritical: Bool

    var id: String { identity?.key ?? "unknown:\(pid)" }
    var ownerLabel: String { uid == 0 ? "root (Sistem)" : (uid == getuid() ? NSUserName() : "UID \(uid)") }
}

struct DetailedProcessGroup: Identifiable, Sendable {
    let id: String
    let rootPID: Int32
    let name: String
    let subtitle: String
    let bundlePath: String?
    let primaryExecutablePath: String
    let cpuPercent: Double
    let cpuTotalSeconds: Double
    let memoryBytes: Int64
    let diskReadBytes: UInt64
    let diskWriteBytes: UInt64
    let isSystemDaemon: Bool
    let isCritical: Bool
    let subprocesses: [SingleProcessEntry]

    var processCount: Int { subprocesses.count }
}

// MARK: - Disk Klasör ve Büyük Dosya Modelleri

struct DiskCategoryItem: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let colorIndex: Int
    let url: URL
    let bytes: Int64
    let itemCount: Int
    let suggestedModule: String? // "systemJunk" veya "uninstaller"
}

struct LargeDiskEntry: Identifiable, Sendable {
    let id: String
    let name: String
    let locationLabel: String
    let url: URL
    let bytes: Int64
    let modifiedDate: Date?
    let isDirectory: Bool
}

// MARK: - Uygulama Bazlı Canlı Ağ Trafiği Modelleri

struct AppNetworkUsage: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let bundlePath: String?
    let pidCount: Int
    let downloadBps: Double
    let uploadBps: Double
    let totalInBytes: UInt64
    let totalOutBytes: UInt64
    let isSystemService: Bool

    var activeSpeedBps: Double { downloadBps + uploadBps }
    var totalCombinedBytes: UInt64 { totalInBytes + totalOutBytes }
}

struct NetworkConnectionDetails: Sendable {
    var gatewayIP: String = "—"
    var dnsServers: [String] = []
    var hardwareMAC: String = "—"
    var ssidOrKind: String = "Ağ Bağlantısı"
    var gatewayPingMs: Double? = nil
}

// MARK: - Tam Süreç ve Kaynak Örnekleyici (Sınırsız + Alt Süreç Kırılımlı)

actor FullProcessSampler {
    static let shared = FullProcessSampler()

    private struct RawEntry {
        let pid: Int32
        let identity: ProcessIdentity?
        var key: String { identity?.key ?? "unknown:\(pid)" }
        let ppid: Int32
        let uid: uid_t
        let rssKB: Double
        let cpuSec: Double
        let path: String
    }

    private var prevTimes: (byIdentity: [String: Double], at: Date)?
    private var smoothedGroupCPU: [String: Double] = [:]

    func sampleAll(
        runningApps: [OptimizationModel.RunningAppMeta],
        forceFreshWindow: Bool
    ) async -> (groups: [DetailedProcessGroup], flat: [SingleProcessEntry], count: Int) {
        let t1 = Date()
        let snap1 = Self.readFullTable()

        let baseTimes: [String: Double]
        let elapsed: Double
        let snapEnd: [RawEntry]

        if !forceFreshWindow,
           let prev = prevTimes,
           t1.timeIntervalSince(prev.at) >= 0.45,
           t1.timeIntervalSince(prev.at) <= 8.0 {
            baseTimes = prev.byIdentity
            elapsed = t1.timeIntervalSince(prev.at)
            snapEnd = snap1
            prevTimes = (Dictionary(snap1.map { ($0.key, $0.cpuSec) }, uniquingKeysWith: { _, last in last }), t1)
        } else {
            let map1 = Dictionary(snap1.map { ($0.key, $0.cpuSec) }, uniquingKeysWith: { _, last in last })
            try? await Task.sleep(for: .milliseconds(500))
            let t2 = Date()
            let snap2 = Self.readFullTable()
            baseTimes = map1
            elapsed = max(0.25, t2.timeIntervalSince(t1))
            snapEnd = snap2
            prevTimes = (Dictionary(snap2.map { ($0.key, $0.cpuSec) }, uniquingKeysWith: { _, last in last }), t2)
        }

        let coreCount = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        let systemAgentSet: Set<String> = [
            "talagentd", "launchservicesd", "logd", "UniversalControl", "Evrensel Denetim",
            "NotificationCenter", "Bildirim Merkezi", "ControlCenter", "Denetim Merkezi",
            "System Events", "Sistem Olayları", "WindowManager", "MenuBarAgent", "airportd", "runningboardd",
            "Siri", "SiriNCService", "Open and Save Panel Service", "com.apple.appkit.xpc.openAndSavePanelService"
        ]
        let friendlySystemMap: [String: (title: String, desc: String)] = [
            "WindowServer": ("WindowServer (Ekran Çizim Motoru)", "macOS pencere, ekran ve kompozisyon yöneticisi"),
            "mds_stores": ("Spotlight İndeksleme", "Dosya aramaları için diski indeksleyen servis"),
            "mds": ("Spotlight Arama Servisi", "macOS Spotlight ana arama motoru"),
            "coreaudiod": ("CoreAudio (Ses Motoru)", "Hoparlör ve mikrofon ses akışı servisi"),
            "backupd": ("Time Machine Yedekleme", "macOS arka plan yedekleme servisi"),
            "cloudd": ("iCloud Eşitleme (cloudd)", "iCloud Drive ve uygulama eşitleme servisi"),
            "nsurlsessiond": ("Arka Plan Ağ Aktarımı", "macOS sistem indirme/yükleme kuyruğu"),
            "Syspolicyd": ("Gatekeeper Güvenlik Denetimi", "Uygulama imza ve güvenlik doğrulama servisi"),
            "syspolicyd": ("Gatekeeper Güvenlik Denetimi", "Uygulama imza ve güvenlik doğrulama servisi")
        ]

        let ownership = ProcessOwnership(apps: runningApps, rows: snapEnd.map { ($0.identity, $0.ppid) })

        struct GroupAcc {
            var key: String
            let rootPID: Int32
            var name: String
            var customDesc: String?
            var bundlePath: String?
            var execPath: String
            var deltaCPUSec: Double
            var totalCPUSec: Double
            var memBytes: Int64
            var diskRead: UInt64
            var diskWrite: UInt64
            var isSys: Bool
            var isCrit: Bool
            var children: [SingleProcessEntry]
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        var groupsMap: [String: GroupAcc] = [:]
        var flatEntries: [SingleProcessEntry] = []
        flatEntries.reserveCapacity(snapEnd.count)

        for raw in snapEnd where raw.pid != myPID {
            let baseName = (raw.path as NSString).lastPathComponent
            if baseName == "ps" { continue }

            let dSec: Double
            if let old = baseTimes[raw.key] {
                dSec = max(0, raw.cpuSec - old)
            } else {
                dSec = 0
            }
            let singleCPU = min(100.0, (dSec / (elapsed * coreCount)) * 100.0)

            // Gerçek fiziksel bellek ayak izi (Etkinlik Monitörü ile birebir uyumlu ri_phys_footprint + root için rss yedeği)
            var physBytes = Int64(raw.rssKB * 1024.0)
            var dRead: UInt64 = 0
            var dWrite: UInt64 = 0
            var ri = rusage_info_v4()
            let rRes = withUnsafeMutablePointer(to: &ri) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reb in
                    proc_pid_rusage(raw.pid, RUSAGE_INFO_V4, reb)
                }
            }
            if rRes == 0 {
                if ri.ri_phys_footprint > 0 {
                    physBytes = Int64(ri.ri_phys_footprint)
                }
                dRead = ri.ri_diskio_bytesread
                dWrite = ri.ri_diskio_byteswritten
            }

            let owner = ownership.owner(of: raw.identity)
            let groupKey = owner?.key ?? raw.key
            var groupTitle = owner?.app.name ?? baseName
            var customDesc: String? = nil
            let bundlePath = owner?.app.bundlePath ?? raw.identity?.applicationPath
            let matchedBundleID = owner?.app.bundleID
            let leaderPID = owner?.app.pid ?? raw.pid
            var isSys = raw.uid == 0
                || raw.path.hasPrefix("/System/")
                || raw.path.hasPrefix("/usr/libexec/")
                || raw.path.hasPrefix("/usr/sbin/")
                || raw.path.hasPrefix("/sbin/")

            if systemAgentSet.contains(baseName) || systemAgentSet.contains(groupTitle) {
                isSys = true
            }
            if groupTitle == "Finder" {
                isSys = false
            }
            if let f = friendlySystemMap[baseName] {
                groupTitle = f.title
                customDesc = f.desc
                isSys = true
            }

            let isCrit = ProcessProtection.isSystemProtected(
                baseName: baseName,
                displayTitle: groupTitle,
                fullPath: raw.path,
                bundlePath: bundlePath,
                bundleID: matchedBundleID
            )

            let single = SingleProcessEntry(
                pid: raw.pid,
                identity: raw.identity,
                ppid: raw.ppid,
                uid: raw.uid,
                name: baseName,
                fullPath: raw.path,
                bundlePath: bundlePath,
                cpuPercent: singleCPU,
                cpuTotalSeconds: raw.cpuSec,
                memoryBytes: physBytes,
                diskReadBytes: dRead,
                diskWriteBytes: dWrite,
                isSystem: isSys,
                isCritical: isCrit
            )
            if physBytes >= 512 * 1024 || singleCPU >= 0.05 {
                flatEntries.append(single)
            }

            if var g = groupsMap[groupKey] {
                g.deltaCPUSec += dSec
                g.totalCPUSec += raw.cpuSec
                g.memBytes += physBytes
                g.diskRead += dRead
                g.diskWrite += dWrite
                if isCrit { g.isCrit = true }
                g.children.append(single)
                groupsMap[groupKey] = g
            } else {
                groupsMap[groupKey] = GroupAcc(
                    key: groupKey,
                    rootPID: leaderPID,
                    name: groupTitle,
                    customDesc: customDesc,
                    bundlePath: bundlePath,
                    execPath: raw.path,
                    deltaCPUSec: dSec,
                    totalCPUSec: raw.cpuSec,
                    memBytes: physBytes,
                    diskRead: dRead,
                    diskWrite: dWrite,
                    isSys: isSys,
                    isCrit: isCrit,
                    children: [single]
                )
            }
        }

        var nextSmooth: [String: Double] = [:]
        var finalGroups: [DetailedProcessGroup] = []
        finalGroups.reserveCapacity(groupsMap.count)

        for (_, g) in groupsMap {
            if g.memBytes < 1024 * 1024 && g.deltaCPUSec <= 0.001 { continue }
            let rawPct = min(100.0, (g.deltaCPUSec / (elapsed * coreCount)) * 100.0)
            let smoothPct: Double
            if let prev = smoothedGroupCPU[g.key] {
                smoothPct = rawPct * 0.72 + prev * 0.28
            } else {
                smoothPct = rawPct
            }
            nextSmooth[g.key] = smoothPct

            let subtitle: String
            if let desc = g.customDesc {
                subtitle = desc
            } else if g.children.count > 1 {
                subtitle = "Ana uygulama + \(g.children.count - 1) alt süreç toplamı"
            } else if g.isSys {
                subtitle = "macOS sistem servisi · PID \(g.rootPID)"
            } else {
                subtitle = "Çalışan uygulama · PID \(g.rootPID)"
            }

            let sortedChildren = g.children.sorted {
                if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                return $0.cpuPercent > $1.cpuPercent
            }

            finalGroups.append(DetailedProcessGroup(
                id: g.key,
                rootPID: g.rootPID,
                name: g.name,
                subtitle: subtitle,
                bundlePath: g.bundlePath,
                primaryExecutablePath: g.execPath,
                cpuPercent: smoothPct,
                cpuTotalSeconds: g.totalCPUSec,
                memoryBytes: g.memBytes,
                diskReadBytes: g.diskRead,
                diskWriteBytes: g.diskWrite,
                isSystemDaemon: g.isSys,
                isCritical: g.isCrit,
                subprocesses: sortedChildren
            ))
        }

        smoothedGroupCPU = nextSmooth
        return (finalGroups, flatEntries, snapEnd.count)
    }

    private static func readFullTable() -> [RawEntry] {
        let out = Shell.run("/bin/ps", ["-axo", "pid=,ppid=,uid=,rss=,time=,comm="]).output
        var list: [RawEntry] = []
        list.reserveCapacity(320)

        for line in out.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard parts.count == 6,
                  let pid = Int32(parts[0]), pid > 0,
                  let ppid = Int32(parts[1]),
                  let uidVal = UInt32(parts[2]) else { continue }
            let rss = Double(parts[3]) ?? 0
            let cpuSec = parseTime(parts[4])
            let identity = ProcessIdentity.capture(pid).flatMap { $0.uid == uidVal ? $0 : nil }
            list.append(RawEntry(pid: pid, identity: identity, ppid: ppid, uid: uidVal,
                                 rssKB: rss, cpuSec: cpuSec, path: identity?.path ?? String(parts[5])))
        }
        return list
    }

    private static func parseTime(_ s: Substring) -> Double {
        let clean = s.replacingOccurrences(of: ",", with: ".")
        let cols = clean.split(separator: ":")
        if cols.count == 2 {
            let mins = Double(cols[0]) ?? 0
            let secs = Double(cols[1]) ?? 0
            return mins * 60.0 + secs
        } else if cols.count == 3 {
            let hrs = Double(cols[0]) ?? 0
            let mins = Double(cols[1]) ?? 0
            let secs = Double(cols[2]) ?? 0
            return hrs * 3600.0 + mins * 60.0 + secs
        }
        return Double(clean) ?? 0
    }
}

// MARK: - Uygulama Bazlı Canlı Ağ Trafiği Örnekleyici (nettop Delta Motoru)

actor NetworkProcessSampler {
    static let shared = NetworkProcessSampler()

    struct Row: Sendable {
        let owner: NetworkProcessResolver.Owner
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    private var resolver: NetworkProcessResolver
    private var previous: (rows: [pid_t: Row], at: Date)?
    private var smoothedRatesByKey: [String: (down: Double, up: Double)] = [:]

    func sampleApps(
        runningApps: [OptimizationModel.RunningAppMeta]? = nil,
        forceFreshWindow: Bool,
        smoothRates: Bool = true
    ) async -> [AppNetworkUsage] {
        let t1 = Date()
        let rows1 = await runNettopOnce(runningApps: runningApps)
        guard !Task.isCancelled, !rows1.isEmpty else { return [] }

        let start: (rows: [pid_t: Row], at: Date)
        let end: (rows: [pid_t: Row], at: Date)
        if !forceFreshWindow, let previous, (0.8...10).contains(t1.timeIntervalSince(previous.at)) {
            start = previous
            end = (rows1, t1)
        } else {
            start = (rows1, t1)
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return [] }
            let t2 = Date()
            let rows2 = await runNettopOnce(runningApps: runningApps)
            guard !Task.isCancelled, !rows2.isEmpty else { return [] }
            end = (rows2, t2)
        }
        previous = end
        return grouped(start: start.rows, end: end.rows, elapsed: max(0.25, end.at.timeIntervalSince(start.at)),
                       smoothRates: smoothRates)
    }

    func grouped(start: [pid_t: Row], end: [pid_t: Row], elapsed: Double, smoothRates: Bool) -> [AppNetworkUsage] {
        struct Bucket {
            let owner: NetworkProcessResolver.Owner
            var pids = 0
            var dIn: UInt64 = 0
            var dOut: UInt64 = 0
            var totIn: UInt64 = 0
            var totOut: UInt64 = 0
        }

        var buckets: [String: Bucket] = [:]
        for (pid, row) in end {
            guard !Task.isCancelled else { return [] }
            guard row.bytesIn > 0 || row.bytesOut > 0 else { continue }

            let key = row.owner.groupKey
            var bucket = buckets[key] ?? Bucket(owner: row.owner)
            bucket.pids += 1
            bucket.totIn += row.bytesIn
            bucket.totOut += row.bytesOut
            // Ortak zaman aralığında önce PID başına farkı al. Yeni veya yeniden
            // kullanılan PID'nin geçmiş baytları anlık hıza katılmaz.
            if let old = start[pid], old.owner.processKey == row.owner.processKey {
                if row.bytesIn >= old.bytesIn { bucket.dIn += row.bytesIn - old.bytesIn }
                if row.bytesOut >= old.bytesOut { bucket.dOut += row.bytesOut - old.bytesOut }
            }
            buckets[key] = bucket
        }

        var nextSmoothed: [String: (down: Double, up: Double)] = [:]
        let list: [AppNetworkUsage] = buckets.values.map { b in
            let rawDown = Double(b.dIn) / elapsed
            let rawUp = Double(b.dOut) / elapsed
            let down: Double
            let up: Double
            if smoothRates {
                // Ana pencerede düşük hızlı arka plan trafiğinin titremesini önle.
                let prev = smoothedRatesByKey[b.owner.groupKey]
                let smoothDown = prev.map { rawDown * 0.60 + $0.down * 0.40 } ?? rawDown
                let smoothUp = prev.map { rawUp * 0.60 + $0.up * 0.40 } ?? rawUp
                down = smoothDown >= 48 ? smoothDown : 0
                up = smoothUp >= 48 ? smoothUp : 0
                nextSmoothed[b.owner.groupKey] = (down, up)
            } else {
                // Menü çubuğu sadece son iki sayacın farkını gösterir.
                down = rawDown
                up = rawUp
            }

            let sub = b.pids > 1 ? "\(b.pids) ağ bağlantısı süreci" : (b.owner.isSystem ? "macOS ağ servisi" : "Uygulama bağlantısı")
            return AppNetworkUsage(
                id: b.owner.groupKey,
                name: b.owner.name,
                subtitle: sub,
                bundlePath: b.owner.bundlePath,
                pidCount: b.pids,
                downloadBps: down,
                uploadBps: up,
                totalInBytes: b.totIn,
                totalOutBytes: b.totOut,
                isSystemService: b.owner.isSystem
            )
        }
        smoothedRatesByKey = nextSmoothed
        return list
    }

    private let readCounters: @Sendable () async -> String

    init(resolver: NetworkProcessResolver = .init(), readCounters: @escaping @Sendable () async -> String = {
        // Ad çözümlemesi tek bir örneği bile saniyelerce geciktirebilir.
        let res = await Shell.runCancellable("/usr/bin/nettop", ["-n", "-P", "-L", "1", "-J", "bytes_in,bytes_out", "-x"])
        return res.status == 0 ? res.output : ""
    }) {
        self.resolver = resolver
        self.readCounters = readCounters
    }

    private func runNettopOnce(runningApps: [OptimizationModel.RunningAppMeta]?) async -> [pid_t: Row] {
        let output = await readCounters()
        // Önbellekte olmayan PID varsa uygulama listesini örnek başına bir kez oku.
        lazy var apps = runningApps ?? OptimizationModel.buildRunningAppsMap()
        var rows: [pid_t: Row] = [:]
        for line in output.split(separator: "\n") {
            guard !Task.isCancelled else { return [:] }
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 3, let dot = cols[0].lastIndex(of: "."),
                  let pid = pid_t(cols[0][cols[0].index(after: dot)...]), pid > 0,
                  let bytesIn = UInt64(cols[1]), let bytesOut = UInt64(cols[2]) else { continue }
            let name = String(cols[0][..<dot])
            let owner = resolver.resolve(pid, name: name, apps: apps)
            rows[pid] = Row(owner: owner, bytesIn: bytesIn, bytesOut: bytesOut)
        }
        resolver.retainOnly(Set(rows.keys))
        return rows
    }
}

// MARK: - Ana Uygulama İçi Kapsamlı Kaynak Denetçisi

@MainActor
final class ResourceInspectorModel: ObservableObject {
    @Published var processGroups: [DetailedProcessGroup] = []
    @Published var flatProcesses: [SingleProcessEntry] = []
    @Published var totalProcessCount: Int = 0
    @Published var refreshingProcesses = false
    @Published var actionFeedback: String?

    @Published var diskCategories: [DiskCategoryItem] = []
    @Published var topAppDataFolders: [LargeDiskEntry] = []
    @Published var largeUserFiles: [LargeDiskEntry] = []
    @Published var localSnapshotCount: Int = 0
    @Published var scanningDisk = false
    @Published var diskScanCompleted = false
    @Published var trashState: TrashState = .loading

    @Published var networkApps: [AppNetworkUsage] = []
    @Published var connectionDetails = NetworkConnectionDetails()
    @Published var refreshingNetwork = false

    private var iconCache: [String: NSImage] = [:]
    private var isSamplingProcesses = false
    private var needsResampleAfterCurrent = false
    private var isSamplingNetwork = false

    func icon(forBundlePath bundlePath: String?, fallbackExecPath: String? = nil) -> NSImage? {
        if let bp = bundlePath, !bp.isEmpty {
            if let cached = iconCache[bp] { return cached }
            if FileManager.default.fileExists(atPath: bp) {
                let img = NSWorkspace.shared.icon(forFile: bp)
                iconCache[bp] = img
                return img
            }
        }
        if let ep = fallbackExecPath, let r = ep.range(of: ".app/") {
            let bp = String(ep[..<r.upperBound].dropLast())
            if let cached = iconCache[bp] { return cached }
            if FileManager.default.fileExists(atPath: bp) {
                let img = NSWorkspace.shared.icon(forFile: bp)
                iconCache[bp] = img
                return img
            }
        }
        return nil
    }

    // MARK: - 1. Bellek & İşlemci Süreç Yenileme

    func refreshAllProcesses(manual: Bool = false) async {
        if isSamplingProcesses {
            if manual {
                needsResampleAfterCurrent = true
            }
            return
        }
        isSamplingProcesses = true
        needsResampleAfterCurrent = false
        if manual || processGroups.isEmpty {
            refreshingProcesses = true
        }
        let runningMap = OptimizationModel.buildRunningAppsMap()
        let result = await FullProcessSampler.shared.sampleAll(runningApps: runningMap, forceFreshWindow: manual)
        processGroups = result.groups
        flatProcesses = result.flat
        totalProcessCount = result.count
        if refreshingProcesses {
            refreshingProcesses = false
        }
        isSamplingProcesses = false
        if needsResampleAfterCurrent {
            needsResampleAfterCurrent = false
            await refreshAllProcesses(manual: true)
        }
    }

    func terminateGroup(_ group: DetailedProcessGroup) {
        if group.isCritical {
            actionFeedback = "\(group.name) macOS'un çalışması için zorunlu bir sistem bileşenidir; sonlandırılamaz."
            return
        }
        let target = ProcessTerminationTarget(
            identities: group.subprocesses.map(\.identity),
            isSystemCritical: group.isCritical
        )
        Task {
            let outcome = await ProcessTerminator.terminate(target)
            self.actionFeedback = outcome.userMessage(for: group.name)
            if outcome.didCloseUserProcesses {
                self.processGroups.removeAll { $0.id == group.id }
            }
            await refreshAllProcesses(manual: true)
            SystemMonitor.shared.updateFull()
        }
    }

    func terminateSingle(_ entry: SingleProcessEntry) {
        if entry.isCritical {
            actionFeedback = "\(entry.name) kritik bir macOS sürecidir; sonlandırılamaz."
            return
        }
        let target = ProcessTerminationTarget(
            identities: [entry.identity],
            isSystemCritical: entry.isCritical
        )
        Task {
            let outcome = await ProcessTerminator.terminate(target)
            self.actionFeedback = outcome.userMessage(for: "\(entry.name) (PID \(entry.pid))")
            if outcome.didCloseUserProcesses {
                self.flatProcesses.removeAll { $0.id == entry.id }
            }
            await refreshAllProcesses(manual: true)
            SystemMonitor.shared.updateFull()
        }
    }

    // MARK: - 2. Disk Klasör Dağılımı & Büyük Dosya Taraması

    func refreshTrashStatus() {
        Task {
            trashState = await TrashService.inspect()
        }
    }

    func scanDiskBreakdown(force: Bool = false) async {
        if scanningDisk || (diskScanCompleted && !force) { return }
        scanningDisk = true
        SystemMonitor.shared.beginTask("Disk: Klasör dağılımı ve büyük dosyalar analiz ediliyor…")
        refreshTrashStatus()

        let result = await Task.detached(priority: .userInitiated) {
            Self.performDiskAnalysis()
        }.value

        diskCategories = result.categories
        topAppDataFolders = result.appDataFolders
        largeUserFiles = result.largeFiles
        localSnapshotCount = result.snapshotCount
        scanningDisk = false
        diskScanCompleted = true
        SystemMonitor.shared.endTask("✓ Disk analizi tamamlandı")
    }

    nonisolated private static func performDiskAnalysis() -> (
        categories: [DiskCategoryItem],
        appDataFolders: [LargeDiskEntry],
        largeFiles: [LargeDiskEntry],
        snapshotCount: Int
    ) {
        let home = FileUtils.home
        let lib = FileUtils.library

        let specs: [(id: String, title: String, sub: String, icon: String, cIdx: Int, url: URL, mod: String?)] = [
            ("apps", "Yüklü Uygulamalar (/Applications)", "Mac'inizde kurulu tüm uygulama paketleri", "square.grid.2x2.fill", 0, URL(fileURLWithPath: "/Applications"), "uninstaller"),
            ("appsupport", "Uygulama Verileri (Application Support)", "Uygulamaların veritabanları, profilleri ve eklentileri", "folder.fill.badge.gearshape", 1, lib.appendingPathComponent("Application Support"), nil),
            ("caches", "Kullanıcı Önbellekleri (~/Library/Caches)", "Geçici hızlandırma dosyaları — güvenle temizlenebilir", "archivebox.fill", 2, lib.appendingPathComponent("Caches"), "systemJunk"),
            ("containers", "Korumalı Uygulama Kapsayıcıları (Containers)", "App Store ve korumalı uygulamaların çalışma alanları", "shippingbox.fill", 3, lib.appendingPathComponent("Containers"), nil),
            ("downloads", "İndirilenler Klasörü", "İnternetten indirdiğiniz kurulum paketleri ve arşivler", "arrow.down.circle.fill", 4, home.appendingPathComponent("Downloads"), nil),
            ("developer", "Geliştirici Araçları & Xcode Verileri", "Derleme önbellekleri, simülatörler ve SDK verileri", "hammer.fill", 5, lib.appendingPathComponent("Developer"), "systemJunk"),
            ("documents", "Belgelerim (~/Documents)", "Kişisel çalışma dosyalarınız ve belgeleriniz", "doc.text.fill", 0, home.appendingPathComponent("Documents"), nil),
            ("desktop", "Masaüstü (~/Desktop)", "Masaüstünde tutulan dosya ve klasörler", "menubar.dock.rectangle", 1, home.appendingPathComponent("Desktop"), nil),
            ("movies", "Filmler ve Ekran Kayıtları (~/Movies)", "Video projeleri ve medya dosyaları", "film.fill", 2, home.appendingPathComponent("Movies"), nil),
            ("pictures", "Resimler ve Fotoğraf Arşivi (~/Pictures)", "Fotoğraflar kütüphanesi ve görseller", "photo.fill", 3, home.appendingPathComponent("Pictures"), nil),
            ("music", "Müzik ve Ses Kütüphanesi (~/Music)", "İndirilmiş müzikler ve ses projeleri", "music.note.list", 4, home.appendingPathComponent("Music"), nil)
        ]

        var categories: [DiskCategoryItem] = []
        for s in specs where FileUtils.exists(s.url) {
            let children = FileUtils.children(of: s.url)
            let bytes = FileUtils.size(of: s.url)
            if bytes > 0 {
                categories.append(DiskCategoryItem(
                    id: s.id,
                    title: s.title,
                    subtitle: s.sub,
                    icon: s.icon,
                    colorIndex: s.cIdx,
                    url: s.url,
                    bytes: bytes,
                    itemCount: children.count,
                    suggestedModule: s.mod
                ))
            }
        }
        categories.sort { $0.bytes > $1.bytes }

        // En çok yer kaplayan Application Support + Caches alt klasörleri
        var appFolders: [LargeDiskEntry] = []
        let dataRoots: [(URL, String)] = [
            (lib.appendingPathComponent("Application Support"), "Application Support"),
            (lib.appendingPathComponent("Caches"), "Önbellek (Caches)")
        ]
        for (root, label) in dataRoots {
            for child in FileUtils.children(of: root) {
                let name = child.lastPathComponent
                if name.hasPrefix(".") { continue }
                let sz = FileUtils.size(of: child)
                if sz >= 25 * 1000 * 1000 {
                    let modDate = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    appFolders.append(LargeDiskEntry(
                        id: child.path,
                        name: name,
                        locationLabel: label,
                        url: child,
                        bytes: sz,
                        modifiedDate: modDate,
                        isDirectory: true
                    ))
                }
            }
        }
        appFolders.sort { $0.bytes > $1.bytes }
        if appFolders.count > 25 { appFolders = Array(appFolders.prefix(25)) }

        // İndirilenler, Masaüstü, Belgeler ve Filmler içindeki büyük tekil dosyalar (>= 20 MB)
        var bigFiles: [LargeDiskEntry] = []
        let userRoots: [(URL, String)] = [
            (home.appendingPathComponent("Downloads"), "İndirilenler"),
            (home.appendingPathComponent("Desktop"), "Masaüstü"),
            (home.appendingPathComponent("Documents"), "Belgeler"),
            (home.appendingPathComponent("Movies"), "Filmler")
        ]
        let fileKeys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey,
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey
        ]

        for (root, label) in userRoots where FileUtils.exists(root) {
            if let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: Array(fileKeys),
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    guard let vals = try? url.resourceValues(forKeys: fileKeys) else { continue }
                    if vals.isSymbolicLink == true { continue }
                    if vals.isPackage == true {
                        enumerator.skipDescendants()
                        let pkgSize = FileUtils.size(of: url)
                        if pkgSize >= 25 * 1000 * 1000 {
                            bigFiles.append(LargeDiskEntry(
                                id: url.path,
                                name: url.lastPathComponent,
                                locationLabel: label,
                                url: url,
                                bytes: pkgSize,
                                modifiedDate: vals.contentModificationDate,
                                isDirectory: true
                            ))
                        }
                        continue
                    }
                    if vals.isRegularFile == true {
                        let sz = Int64(vals.totalFileAllocatedSize ?? vals.fileAllocatedSize ?? 0)
                        if sz >= 20 * 1000 * 1000 {
                            bigFiles.append(LargeDiskEntry(
                                id: url.path,
                                name: url.lastPathComponent,
                                locationLabel: label,
                                url: url,
                                bytes: sz,
                                modifiedDate: vals.contentModificationDate,
                                isDirectory: false
                            ))
                        }
                    }
                }
            }
        }
        bigFiles.sort { $0.bytes > $1.bytes }
        if bigFiles.count > 30 { bigFiles = Array(bigFiles.prefix(30)) }

        // APFS yerel Time Machine anlık görüntü sayısı
        let tmOut = Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]).output
        let snapCount = tmOut.split(separator: "\n").filter { $0.contains("com.apple.") }.count

        return (categories, appFolders, bigFiles, snapCount)
    }

    // MARK: - 3. Canlı Uygulama Bazlı Ağ Trafiği & Bağlantı Bilgileri

    func refreshNetworkApps(manual: Bool = false) async {
        guard !isSamplingNetwork else { return }
        isSamplingNetwork = true
        // Yalnızca kullanıcı elle "Yenile" butonuna bastığında veya liste ilk kez yüklenirken spinner göster!
        if manual || networkApps.isEmpty {
            refreshingNetwork = true
        }
        let apps = await NetworkProcessSampler.shared.sampleApps(forceFreshWindow: manual)
        networkApps = apps
        if refreshingNetwork {
            refreshingNetwork = false
        }
        isSamplingNetwork = false
    }

    private var metadataRequest: UInt64 = 0

    func refreshConnectionMetadata() async {
        metadataRequest &+= 1
        let request = metadataRequest
        let activeIF = SystemMonitor.shared.activeInterface
        guard activeIF != "—" else {
            connectionDetails = NetworkConnectionDetails()
            return
        }
        let details = await Task.detached(priority: .utility) { () -> NetworkConnectionDetails in
            var d = NetworkConnectionDetails()

            // Varsayılan Ağ Geçidi (Modem IP)
            let routeOut = Shell.run("/sbin/route", ["-n", "get", "default"]).output
            for line in routeOut.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("gateway:") {
                    d.gatewayIP = t.replacingOccurrences(of: "gateway:", with: "").trimmingCharacters(in: .whitespaces)
                }
            }

            // Aktif DNS Sunucuları
            let dnsOut = Shell.run("/usr/sbin/scutil", ["--dns"]).output
            var seenDNS = Set<String>()
            var dnsList: [String] = []
            for line in dnsOut.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("nameserver[") {
                    if let colon = t.firstIndex(of: ":") {
                        let ip = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        if !ip.isEmpty && seenDNS.insert(ip).inserted {
                            dnsList.append(ip)
                        }
                    }
                }
            }
            d.dnsServers = Array(dnsList.prefix(4))

            // Donanım arayüz türü ve MAC adresi
            let ifOut = Shell.run("/sbin/ifconfig", [activeIF]).output
            for line in ifOut.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("ether ") {
                    d.hardwareMAC = String(t.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                }
            }
            d.ssidOrKind = activeIF == "en0" ? "Wi-Fi / Birincil Ağ (\(activeIF))" : "Ağ Arayüzü (\(activeIF))"

            // Modem Gecikmesi (Gateway Ping)
            if d.gatewayIP != "—" && !d.gatewayIP.isEmpty {
                let pingOut = Shell.run("/sbin/ping", ["-c", "1", "-W", "800", d.gatewayIP]).output
                if let r = pingOut.range(of: "time=") {
                    let after = pingOut[r.upperBound...]
                    if let space = after.firstIndex(of: " ") {
                        d.gatewayPingMs = Double(after[..<space])
                    }
                }
            }

            return d
        }.value

        guard !Task.isCancelled, request == metadataRequest, activeIF == SystemMonitor.shared.activeInterface else { return }
        connectionDetails = details
    }
}
