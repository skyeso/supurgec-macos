import AppKit
import Darwin

struct LeftoverItem: Identifiable, Hashable, Sendable {
    let id = UUID()
    let target: FileUtils.Target
    var url: URL { target.url }
    let size: Int64
    let kind: String
    let requiresAdmin: Bool
    var selected: Bool

    var name: String { url.lastPathComponent }
}

struct AppInfo: Identifiable, Equatable, Sendable {
    let target: FileUtils.Target
    var url: URL { target.url }
    let name: String
    let bundleID: String
    let executableName: String
    let version: String
    let privilegedHelpers: [String]
    let embeddedBundleIDs: [String]
    let isSystem: Bool
    let isSIPProtected: Bool
    var size: Int64?
    var id: String { url.path }

    static func == (a: AppInfo, b: AppInfo) -> Bool { a.id == b.id && a.size == b.size }
}

@MainActor
final class UninstallerModel: ObservableObject {
    nonisolated static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    @Published private(set) var icons: [String: NSImage] = [:]

    @Published var apps: [AppInfo] = []
    @Published var loading = false
    @Published var search = ""

    /// Sağ panelde incelenen tekil uygulama
    @Published var selectedID: String?
    /// Çoklu seçim kutucuğu işaretlenmiş uygulamalar
    @Published var checkedIDs: Set<String> = []
    /// Her uygulama için bulunan kalıntıların önbelleği
    @Published var leftoversByApp: [String: [LeftoverItem]] = [:]
    @Published var scanningAppIDs: Set<String> = []

    @Published var working = false
    /// Varsayılan olarak kalıcı ve kökten yok etme AÇIK (Çöp Kutusu'nda bekleyen uygulama Oturum Açma Öğeleri'nde iz bırakabildiği için!)
    @Published var permanentDelete = true
    @Published var message: String?

    var filtered: [AppInfo] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? apps : apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
        return base.sorted { a, b in
            let sa = a.size ?? -1
            let sb = b.size ?? -1
            if sa != sb { return sa > sb }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var selectedApp: AppInfo? { checkedApps.first ?? apps.first { $0.id == selectedID } }

    var checkedApps: [AppInfo] {
        apps.filter { checkedIDs.contains($0.id) && !$0.isSIPProtected }
    }

    /// Kaldırılacak hedef uygulamalar: Çoklu seçim varsa işaretliler, yoksa sağda açık olan uygulama.
    var activeTargetApps: [AppInfo] {
        if !checkedApps.isEmpty { return checkedApps }
        if let s = selectedApp { return [s] }
        return []
    }

    func leftovers(for appID: String) -> [LeftoverItem] {
        leftoversByApp[appID] ?? []
    }

    func leftoversSelectedSize(for appID: String) -> Int64 {
        leftovers(for: appID).reduce(0) { $0 + ($1.selected ? $1.size : 0) }
    }

    var batchTotalSize: Int64 {
        activeTargetApps.reduce(Int64(0)) { acc, app in
            acc + (app.size ?? 0) + leftoversSelectedSize(for: app.id)
        }
    }

    var batchLeftoverCount: Int {
        activeTargetApps.reduce(0) { $0 + leftovers(for: $1.id).filter(\.selected).count }
    }

    func toggleLeftover(appID: String, index: Int) {
        guard !working, var list = leftoversByApp[appID], list.indices.contains(index) else { return }
        list[index].selected.toggle()
        leftoversByApp[appID] = list
    }

    // MARK: - Uygulama Listeleme ve Seçim

    func load() async {
        guard !working, !loading, scanningAppIDs.isEmpty else { return }
        loading = true
        SystemMonitor.shared.beginTask("Kaldırıcı: Uygulamalar ve boyutları taranıyor…")
        let found = await Task.detached(priority: .userInitiated) { () -> [AppInfo] in
            let rawApps = Self.findApps()
            return await withTaskGroup(of: (Int, Int64).self) { group in
                for (idx, app) in rawApps.enumerated() {
                    let url = app.url
                    group.addTask(priority: .utility) {
                        (idx, FileUtils.size(of: url))
                    }
                }
                var sized = rawApps
                for await (idx, sz) in group {
                    sized[idx].size = sz
                }
                return sized.sorted { a, b in
                    let sa = a.size ?? 0
                    let sb = b.size ?? 0
                    if sa != sb { return sa > sb }
                    return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                }
            }
        }.value
        apps = found
        leftoversByApp.removeAll()
        checkedIDs.formIntersection(found.map(\.id))
        icons = Dictionary(found.map { ($0.id, NSWorkspace.shared.icon(forFile: $0.id)) }, uniquingKeysWith: { first, _ in first })
        for app in activeTargetApps { await ensureLeftoversScanned(for: app) }
        loading = false
        SystemMonitor.shared.endTask()
    }

    func select(_ app: AppInfo) async {
        guard !working, !loading else { return }
        if checkedIDs.count == 1 && !checkedIDs.contains(app.id) { checkedIDs.removeAll() }
        selectedID = app.id
        await ensureLeftoversScanned(for: app)
    }

    func toggleCheck(_ app: AppInfo) {
        guard !working, !loading, !app.isSIPProtected else { return }
        if checkedIDs.contains(app.id) {
            checkedIDs.remove(app.id)
        } else {
            checkedIDs.insert(app.id)
            Task { await ensureLeftoversScanned(for: app) }
        }
        if checkedIDs.count == 1 { selectedID = checkedIDs.first }
    }

    func clearSelection() {
        checkedIDs.removeAll()
    }

    func ensureLeftoversScanned(for app: AppInfo) async {
        guard !working, !Self.isSelf(app.url, id: app.bundleID) else { return }
        if leftoversByApp[app.id] != nil || scanningAppIDs.contains(app.id) { return }
        scanningAppIDs.insert(app.id)
        SystemMonitor.shared.beginTask("\(app.name) tüm sistem kalıntıları taranıyor…")
        let allAppsSnapshot = apps
        let found = await Task.detached(priority: .userInitiated) {
            Self.findLeftovers(app: app, allInstalledApps: allAppsSnapshot)
        }.value
        leftoversByApp[app.id] = found
        scanningAppIDs.remove(app.id)
        SystemMonitor.shared.endTask()
    }

    struct Selection: Sendable {
        let app: AppInfo
        let items: [LeftoverItem]
    }

    struct Plan: Sendable {
        let selections: [Selection]
        let reset: Bool
        let permanently: Bool

        var title: String {
            let label = selections.count == 1 ? selections[0].app.name : "\(selections.count) uygulama"
            return reset ? "\(label) verileri sıfırlansın mı?" : "\(label) kaldırılsın mı?"
        }

        var detail: String {
            let paths = selections.map { "\($0.app.url.path) · \($0.items.count) seçili kalıntı" }.joined(separator: "\n")
            let scope = reset ? "Uygulama korunacak. Seçili veriler" : "Paketler ve seçili veriler"
            let action = permanently ? "kalıcı olarak silinecek." : "Çöp Kutusu’na taşınacak. Taşınamayan öğeler atlanacak."
            return "\(paths)\n\n\(scope) \(action)"
        }
    }

    func makePlan(reset: Bool) -> Plan? {
        let targets = activeTargetApps
        guard !working, !loading, !targets.isEmpty, !reset || targets.count == 1,
              targets.allSatisfy({ (reset || !$0.isSIPProtected) && !scanningAppIDs.contains($0.id)
                  && leftoversByApp[$0.id] != nil && !Self.isSelf($0.url, id: $0.bundleID) }) else { return nil }
        let selections = targets.map { Selection(app: $0, items: leftovers(for: $0.id).filter(\.selected)) }
        guard !reset || !selections[0].items.isEmpty else { return nil }
        return Plan(selections: selections, reset: reset, permanently: permanentDelete)
    }

    private struct Outcome: Sendable {
        var removed = Set<String>()
        var failures: [String] = []
        var bytes: Int64 = 0
    }

    func execute(_ plan: Plan) async {
        guard !working, !plan.selections.isEmpty else { return }
        working = true
        message = nil
        SystemMonitor.shared.beginTask("Kaldırma hedefleri doğrulanıyor…")
        let outcome = await Task.detached(priority: .userInitiated) {
            await Self.perform(plan)
        }.value

        let removed = outcome.removed
        let appCount = apps.filter { removed.contains($0.id) }.count
        apps.removeAll { removed.contains($0.id) }
        checkedIDs.subtract(removed)
        if let selectedID, removed.contains(selectedID) { self.selectedID = checkedApps.first?.id }
        for selection in plan.selections {
            let id = selection.app.id
            if removed.contains(id) {
                leftoversByApp.removeValue(forKey: id)
                icons.removeValue(forKey: id)
            } else {
                leftoversByApp[id]?.removeAll { removed.contains($0.url.path) }
            }
        }
        let verb = plan.permanently ? "kalıcı silindi" : "Çöp Kutusu’na taşındı"
        let result = "\(appCount) uygulama ve \(removed.count - appCount) kalıntı (\(outcome.bytes.formattedBytes)) \(verb)."
        if outcome.failures.isEmpty {
            message = result
        } else {
            message = "⚠️ \(result) Atlanan veya başarısız hedef sayısı \(outcome.failures.count). "
                + outcome.failures.prefix(4).joined(separator: ", ")
        }
        working = false
        SystemMonitor.shared.endTask(outcome.failures.isEmpty ? "✓ İşlem tamamlandı" : "⚠️ Bazı hedefler korundu")
    }

    private struct Entry: Sendable {
        let target: FileUtils.Target
        let size: Int64
        let bootoutDomain: String?
        let preferenceDomain: String?
    }

    nonisolated private static func perform(_ plan: Plan) async -> Outcome {
        var result = Outcome()
        let installed = findApps()
        var handled = Set<String>()
        for selection in plan.selections {
            let approved = selection.app
            await SystemMonitor.shared.updateTask("\(approved.name) denetleniyor…")
            guard let app = installed.first(where: { $0.target == approved.target && $0.bundleID == approved.bundleID }),
                  (plan.reset || !app.isSIPProtected), !isSelf(app.url, id: app.bundleID),
                  app.target.isCurrent, await closeApplication(app), app.target.isCurrent,
                  bundleID(at: app.url) == app.bundleID else {
                result.failures.append("\(approved.name) (kapanmadı veya paket değişti)")
                continue
            }
            // Yeni bir kurulum veya değişmiş servis dosyası onaylı listeyi genişletemez.
            let current = findLeftovers(app: app, allInstalledApps: installed, measure: false)
            let verified = Set(current.map(\.target))
            var entries: [Entry] = []
            for item in selection.items {
                guard verified.contains(item.target), item.target.isCurrent else {
                    result.failures.append(item.url.path)
                    continue
                }
                let parent = item.url.deletingLastPathComponent()
                let service = serviceDomain(for: item.target)
                let domain = item.url.deletingPathExtension().lastPathComponent
                let preference = parent.path == FileUtils.library.appendingPathComponent("Preferences").path
                    && item.url.pathExtension == "plist" && ([app.bundleID] + app.embeddedBundleIDs).contains(domain)
                    && validDomain(domain)
                entries.append(Entry(target: item.target, size: item.size, bootoutDomain: service,
                                     preferenceDomain: preference ? domain : nil))
            }
            if !plan.reset {
                entries.append(Entry(target: app.target, size: approved.size ?? 0, bootoutDomain: nil, preferenceDomain: nil))
            }

            var admin: [Entry] = []
            func record(_ entry: Entry) {
                if result.removed.insert(entry.target.url.path).inserted { result.bytes += entry.size }
            }
            for entry in entries {
                let target = entry.target
                let path = target.url.path
                guard handled.insert(path).inserted else { continue }
                guard target.isCurrent, app.target.isCurrent, !isSelf(target.url, id: app.bundleID) else {
                    result.failures.append(path)
                    continue
                }
                if plan.permanently && canElevate(target) &&
                    (entry.bootoutDomain != nil || !FileManager.default.isWritableFile(atPath: target.url.deletingLastPathComponent().path)) {
                    admin.append(entry)
                    continue
                }
                if let domain = entry.bootoutDomain {
                    guard FileManager.default.isWritableFile(atPath: target.url.deletingLastPathComponent().path),
                          Shell.run("/bin/launchctl", ["bootout", domain, path]).status == 0 else {
                        result.failures.append("\(path) (servis durdurulamadı)")
                        continue
                    }
                }
                do {
                    if plan.permanently {
                        if let domain = entry.preferenceDomain, target.isCurrent {
                            let deleted = Shell.run("/usr/bin/defaults", ["delete", domain])
                            if deleted.status == 0 && target.confirmedAbsent { record(entry); continue }
                            guard deleted.status == 0 else { throw POSIXError(.EIO) }
                        }
                        try target.remove()
                    } else {
                        try target.moveToTrash()
                    }
                    record(entry)
                } catch {
                    if plan.permanently && canElevate(target) && target.isCurrent {
                        admin.append(entry)
                    } else {
                        result.failures.append(path)
                    }
                }
            }

            if plan.permanently && !admin.isEmpty {
                let commands = admin.enumerated().compactMap { index, entry -> String? in
                    guard let command = adminCommand(for: entry) else { return nil }
                    return "if \(command); then printf 'removed-\(index)\\n'; fi"
                }
                var completed = Set<String>()
                if !commands.isEmpty {
                    let response = await Shell.runAsAdminAsync(commands.joined(separator: "; "))
                    if response.ok {
                        completed = Set(response.output.split(whereSeparator: \.isNewline).map(String.init))
                    }
                }
                for (index, entry) in admin.enumerated() {
                    if completed.contains("removed-\(index)") && entry.target.confirmedAbsent { record(entry) }
                    else { result.failures.append(entry.target.url.path) }
                }
            }
            if result.removed.contains(app.id) {
                _ = Shell.run(lsregisterPath, ["-u", app.url.path])
            }
        }
        return result
    }

    nonisolated private static func serviceDomain(for target: FileUtils.Target) -> String? {
        let parent = target.url.deletingLastPathComponent().path
        guard parent == target.root.path else { return nil }
        if parent == "/Library/LaunchDaemons" { return "system" }
        if parent == "/Library/LaunchAgents" || parent == FileUtils.library.appendingPathComponent("LaunchAgents").path {
            return "gui/\(getuid())"
        }
        return nil
    }

    nonisolated private static func canElevate(_ target: FileUtils.Target) -> Bool {
        let roots = locations.filter { $0.admin && $0.url.path != "/Users/Shared" }.map(\.url)
            + applicationRoots.filter { $0.path == "/Applications" }
        return roots.contains { $0.path == target.root.path && FileUtils.isBelow(target.url, root: $0) }
    }

    /// Parola isteminden sonra da her bileşeni denetle. Fiziksel üst dizini sabitle ve yalnızca
    /// bu dizine göre tek bir yaprak adı kullan. Bir hedefin hatası diğerini yetkilendirmez.
    nonisolated private static func adminCommand(for entry: Entry) -> String? {
        let t = entry.target
        let parent = t.url.deletingLastPathComponent()
        guard canElevate(t), t.isCurrent, !isSelf(t.url, id: ""),
              t.url.path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        var commands = ["cd /"]
        for component in parent.pathComponents.dropFirst() {
            let child = Shell.quote("./" + component)
            commands += ["[ ! -L \(child) ]", "cd -P \(child)"]
        }
        let name = Shell.quote("./" + t.url.lastPathComponent)
        let checks = [
            "[ \"$(/bin/pwd -P)\" = \(Shell.quote(parent.path)) ]",
            "[ \"$(/usr/bin/stat -f '%d:%i' .)\" = '\(t.parent.dev):\(t.parent.ino)' ]",
            "[ ! -L \(name) ]",
            "[ \"$(/usr/bin/stat -f '%d:%i' \(name))\" = '\(t.file.dev):\(t.file.ino)' ]"
        ]
        if let domain = entry.bootoutDomain {
            commands += checks + ["/bin/launchctl bootout \(Shell.quote(domain)) \(name)"]
        }
        commands += checks + ["/bin/rm -r \(name)"]
        return "( " + commands.joined(separator: " && ") + " )"
    }

    private struct ProcessIdentity: Equatable, Sendable {
        let pid: pid_t
        let path: String
        let seconds: UInt64
        let microseconds: UInt64

        init?(_ pid: pid_t, inside app: URL) {
            guard pid > 1, pid != getpid() else { return nil }
            var info = proc_bsdinfo()
            let length = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, length) == length,
                  info.pbi_uid == getuid(), info.pbi_pid == UInt32(pid) else { return nil }
            var buffer = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &buffer, 4096) > 0, let path = String(validatingUTF8: buffer),
                  path.hasPrefix(app.path + "/"), path != Bundle.main.executablePath else { return nil }
            self.pid = pid
            self.path = path
            seconds = info.pbi_start_tvsec
            microseconds = info.pbi_start_tvusec
        }
    }

    nonisolated private static func processes(in app: URL) -> [ProcessIdentity]? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var ids = [pid_t](repeating: 0, count: Int(count) + 128)
        let used = ids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard used > 0, used < ids.count else { return nil }
        return ids.prefix(Int(used)).compactMap { ProcessIdentity($0, inside: app) }
    }

    nonisolated private static func closeApplication(_ app: AppInfo) async -> Bool {
        guard !isSelf(app.url, id: app.bundleID), let initial = processes(in: app.url) else { return false }
        let requested = await MainActor.run { () -> Set<pid_t>? in
            var pids = Set<pid_t>()
            for running in NSWorkspace.shared.runningApplications where running.bundleURL?.path == app.id {
                let pid = running.processIdentifier
                guard pid != getpid(), running.bundleIdentifier == app.bundleID,
                      let identity = ProcessIdentity(pid, inside: app.url), initial.contains(identity),
                      running.executableURL?.path == identity.path, running.terminate() else { return nil }
                pids.insert(pid)
            }
            return pids
        }
        guard let requested else { return false }
        // Kaydetme penceresini ve kullanıcı iptalini zorla geçme.
        for _ in 0..<50 {
            if !requested.contains(where: { ProcessIdentity($0, inside: app.url) != nil }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let remaining = processes(in: app.url) else { return false }
        for process in remaining {
            guard !requested.contains(process.pid), initial.contains(process), app.target.isCurrent,
                  process.path != app.url.appendingPathComponent("Contents/MacOS/\(app.executableName)").path,
                  process.pid != getpid(), ProcessIdentity(process.pid, inside: app.url) == process else { return false }
            if Darwin.kill(process.pid, SIGTERM) != 0 && errno != ESRCH { return false }
        }
        for _ in 0..<20 {
            if !remaining.contains(where: { ProcessIdentity($0.pid, inside: app.url) != nil }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return processes(in: app.url)?.isEmpty == true
    }

    nonisolated private static var applicationRoots: [URL] {
        [URL(fileURLWithPath: "/Applications"), FileUtils.home.appendingPathComponent("Applications"),
         URL(fileURLWithPath: "/System/Applications"), URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications")]
    }

    nonisolated private static var ownIDs: Set<String> {
        Set(["com.eso.supurgec", Bundle.main.bundleIdentifier?.lowercased()].compactMap { $0 })
    }

    nonisolated private static func isSelf(_ url: URL, id: String) -> Bool {
        let own = Bundle.main.bundleURL
        return url.path == own.path || FileUtils.isBelow(url, root: own) || FileUtils.isBelow(own, root: url)
            || ownIDs.contains(id.lowercased()) || Bundle.main.executablePath == url.path
    }

    nonisolated private static func validDomain(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#,
                    options: .regularExpression) != nil && !value.utf8.contains(0)
    }

    nonisolated private static func plist(_ url: URL) -> [String: Any]? {
        guard FileUtils.isPlainPath(url) else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= 4 * 1024 * 1024,
              let data = try? handle.read(upToCount: Int(info.st_size)), data.count == info.st_size else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    nonisolated private static func bundleID(at url: URL) -> String? {
        guard url.pathExtension.lowercased() == "app",
              let info = plist(url.appendingPathComponent("Contents/Info.plist")),
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        return id
    }

    nonisolated static func findApps() -> [AppInfo] {
        var seen = Set<FileUtils.FileInodeKey>()
        var result: [AppInfo] = []
        func add(_ url: URL, under root: URL) {
            guard url.pathExtension.lowercased() == "app", !isSelf(url, id: ""),
                  let target = try? FileUtils.Target(url, under: root), target.type == S_IFDIR,
                  seen.insert(target.file).inserted,
                  let info = plist(url.appendingPathComponent("Contents/Info.plist")),
                  let id = info["CFBundleIdentifier"] as? String, !id.isEmpty, !isSelf(url, id: id) else { return }
            let helpers = (info["SMPrivilegedExecutables"] as? [String: Any]).map { Array($0.keys) } ?? []
            let loginItems = FileUtils.children(of: url.appendingPathComponent("Contents/Library/LoginItems"))
            let embedded = loginItems.compactMap { bundleID(at: $0) }.filter { !ownIDs.contains($0.lowercased()) }
            let system = root.path.hasPrefix("/System/")
            result.append(AppInfo(
                target: target,
                name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                bundleID: id, executableName: info["CFBundleExecutable"] as? String ?? "",
                version: info["CFBundleShortVersionString"] as? String ?? "",
                privilegedHelpers: helpers, embeddedBundleIDs: embedded,
                isSystem: system || id.hasPrefix("com.apple."), isSIPProtected: system
            ))
        }
        for root in applicationRoots {
            for url in FileUtils.children(of: root) {
                if url.pathExtension.lowercased() == "app" { add(url, under: root) }
                else if FileUtils.isDirectory(url) {
                    for child in FileUtils.children(of: url) { add(child, under: root) }
                }
            }
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    nonisolated private static var locations: [(url: URL, kind: String, admin: Bool, allowVendorSubscan: Bool)] {
        let userLib = FileUtils.library
        let sysLib = URL(fileURLWithPath: "/Library")
        return [
            // Kullanıcı düzeyi (~/Library)
            (userLib.appendingPathComponent("Application Support"), "Uygulama Verisi", false, true),
            (userLib.appendingPathComponent("Caches"), "Önbellek", false, true),
            (userLib.appendingPathComponent("Preferences"), "Tercih Dosyası", false, false),
            (userLib.appendingPathComponent("Preferences/ByHost"), "Tercih Dosyası", false, false),
            (userLib.appendingPathComponent("Containers"), "Uygulama Kapsayıcısı", false, false),
            (userLib.appendingPathComponent("Group Containers"), "Ortak Grup Kapsayıcısı", false, false),
            (userLib.appendingPathComponent("Saved Application State"), "Pencere Durumu", false, false),
            (userLib.appendingPathComponent("Logs"), "Günlük (Log)", false, true),
            (userLib.appendingPathComponent("Logs/DiagnosticReports"), "Çökme Raporu", false, false),
            (userLib.appendingPathComponent("HTTPStorages"), "Web / Ağ Verisi", false, false),
            (userLib.appendingPathComponent("WebKit"), "WebKit Önbelleği", false, false),
            (userLib.appendingPathComponent("Cookies"), "Çerez Dosyası", false, false),
            (userLib.appendingPathComponent("Application Scripts"), "Uygulama Betiği", false, false),
            (userLib.appendingPathComponent("Caches/com.apple.helpd/Generated"), "Yardım Önbelleği", false, false),
            (userLib.appendingPathComponent("LaunchAgents"), "Başlangıç Servisi (Kullanıcı)", false, false),

            // Sistem düzeyi (/Library + Receipts + Shared)
            (sysLib.appendingPathComponent("Application Support"), "Sistem Uygulama Verisi", true, true),
            (sysLib.appendingPathComponent("Caches"), "Sistem Önbelleği", true, true),
            (sysLib.appendingPathComponent("Preferences"), "Sistem Tercihi", true, false),
            (sysLib.appendingPathComponent("Logs"), "Sistem Günlüğü", true, true),
            (sysLib.appendingPathComponent("Logs/DiagnosticReports"), "Sistem Çökme Raporu", true, false),
            (sysLib.appendingPathComponent("LaunchAgents"), "Başlangıç Servisi (Tüm Kullanıcılar)", true, false),
            (sysLib.appendingPathComponent("LaunchDaemons"), "Arka Plan Sistem Servisi (Daemon)", true, false),
            (sysLib.appendingPathComponent("PrivilegedHelperTools"), "Yetkili Yardımcı Araç (Helper)", true, false),
            (sysLib.appendingPathComponent("Extensions"), "Çekirdek Uzantısı", true, false),
            (sysLib.appendingPathComponent("StagedExtensions"), "Önbellekli Uzantı", true, false),
            (URL(fileURLWithPath: "/Users/Shared"), "Paylaşılan Klasör Verisi", true, false),
            (URL(fileURLWithPath: "/private/var/db/receipts"), "Kurulum Kaydı (Receipt)", true, false),
            // Çöp Kutusu'nda önceden kalmış aynı uygulamaya ait kopyalar (Oturum Açma Öğeleri'nde hayalet kayıt bırakmaması için!)
            (FileUtils.home.appendingPathComponent(".Trash"), "Çöp Kutusu'ndaki Eski Kopya", false, false),
        ]
    }

    nonisolated static func findLeftovers(app: AppInfo, allInstalledApps: [AppInfo], measure: Bool = true) -> [LeftoverItem] {
        guard !isSelf(app.url, id: app.bundleID), app.target.isCurrent,
              bundleID(at: app.url) == app.bundleID else { return [] }
        let otherApps = allInstalledApps.filter { $0.id != app.id }
        let otherIDs = Set(otherApps.flatMap { [$0.bundleID] + $0.embeddedBundleIDs + $0.privilegedHelpers }
            .map { $0.lowercased() }.filter { !$0.isEmpty }).union(ownIDs)
        let bid = app.bundleID.lowercased()
        // Birden fazla kurulu kopyanın ortak dosyaları tek bir kopyaya ait sayılamaz.
        guard !otherIDs.contains(bid) else { return [] }
        let known = Set(([app.bundleID] + app.embeddedBundleIDs).filter(validDomain).map { $0.lowercased() })
            .subtracting(otherIDs)
        let helpers = Set(app.privilegedHelpers.map { $0.lowercased() }.filter { $0.hasPrefix(bid + ".") })
        let names = [app.name, app.url.deletingPathExtension().lastPathComponent, app.executableName]
        let otherNames = Set(otherApps.flatMap { [$0.name, $0.url.deletingPathExtension().lastPathComponent, $0.executableName] }
            .map { normalizeToken($0.lowercased()) })
        let generic: Set<String> = ["mail", "notes", "music", "books", "maps", "home", "logs", "apple", "google",
            "microsoft", "adobe", "jetbrains", "github", "gitlab", "electron", "mozilla", "system", "software",
            "shared", "data", "cache", "caches", "preferences", "diagnosticreports", "byhost", "retired"]
        let productNames = Set(names.map { normalizeToken($0.lowercased()) }.filter { $0.count >= 4 })
            .subtracting(generic).subtracting(otherNames)
        let parts = bid.split(separator: ".")
        let vendor = parts.count >= 3 ? normalizeToken(String(parts[1])) : ""
        let product = parts.count >= 3 ? normalizeToken(String(parts.last ?? "")) : ""
        let vendorFolders: Set<String> = vendor.count < 3 ? [] : [vendor, vendor + "software", vendor + "inc", vendor + "labs"]

        func belongsToOther(_ value: String) -> Bool {
            let lower = value.lowercased()
            return otherIDs.contains(where: { id in
                if lower == id { return true }
                // Ebeveyn kimliği, daha uzun ve doğrulanmış kendi kimliğini engellemesin.
                if known.contains(where: { $0.hasPrefix(id + ".") && (lower == $0 || lower.hasPrefix($0 + ".")) }) { return false }
                return lower.hasPrefix(id + ".") || lower.hasPrefix(id + "-") || lower.hasPrefix(id + "_")
                    || lower.contains("." + id + ".") || lower.hasSuffix("." + id)
            })
        }

        func serviceOwned(_ url: URL) -> Bool {
            guard url.pathExtension.lowercased() == "plist", let dict = plist(url) else { return false }
            if let label = dict["Label"] as? String, belongsToOther(label) { return false }
            let associated = dict["AssociatedBundleIdentifiers"] as? [String]
                ?? (dict["AssociatedBundleIdentifiers"] as? String).map { [$0] } ?? []
            let executable = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first
            if let executable, otherApps.contains(where: { executable.hasPrefix($0.id + "/") })
                || executable.hasPrefix(Bundle.main.bundleURL.path + "/") { return false }
            if !associated.isEmpty {
                return associated.allSatisfy { known.contains($0.lowercased()) && !belongsToOther($0) }
            }
            guard let executable, executable.hasPrefix(app.id + "/"), !executable.utf8.contains(0) else { return false }
            let actual = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
            return FileUtils.isBelow(actual, root: app.url) && FileManager.default.isExecutableFile(atPath: actual.path)
                && (try? FileUtils.Target(actual, under: app.url))?.type == S_IFREG
        }

        func reportOwned(_ url: URL) -> Bool {
            guard ["ips", "crash", "hang", "spin"].contains(url.pathExtension.lowercased()),
                  let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 8192) else { return false }
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
            if let head = lines.first, let json = try? JSONSerialization.jsonObject(with: Data(head.utf8)) as? [String: Any],
               let id = json["bundleID"] as? String { return known.contains(id.lowercased()) }
            return lines.contains { line in
                guard line.hasPrefix("Identifier:") else { return false }
                return known.contains(line.dropFirst(11).trimmingCharacters(in: .whitespaces).lowercased())
            }
        }

        var found: [LeftoverItem] = []
        var seen = Set<String>()
        func append(_ target: FileUtils.Target, kind: String, admin: Bool, selected: Bool) {
            let url = target.url
            guard seen.insert(url.path).inserted, !isSelf(url, id: ""), !belongsToOther(url.lastPathComponent),
                  target.isCurrent else { return }
            let writable = FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path)
            found.append(LeftoverItem(target: target, size: measure ? FileUtils.size(of: url) : 0, kind: kind,
                                      requiresAdmin: admin || !writable, selected: selected))
        }

        for loc in locations {
            let directory = loc.url.lastPathComponent
            let diagnostic = directory == "DiagnosticReports"
            let service = directory == "LaunchAgents" || directory == "LaunchDaemons"
            let preference = directory == "Preferences" || directory == "ByHost"
            func consider(_ url: URL, nested: Bool = false) {
                let name = url.lastPathComponent
                let lower = name.lowercased()
                guard !name.hasPrefix("."), !belongsToOther(lower), !isSelf(url, id: ""),
                      let target = try? FileUtils.Target(url, under: loc.url),
                      target.type == S_IFDIR || target.type == S_IFREG else { return }
                let folder = target.type == S_IFDIR
                let normalized = normalizeToken(lower.replacingOccurrences(of: ".localized", with: ""))
                func add(_ selected: Bool) {
                    append(target, kind: loc.kind, admin: loc.admin, selected: selected)
                }
                if directory == ".Trash" {
                    guard folder, url.pathExtension.lowercased() == "app", bundleID(at: url) == app.bundleID,
                          let info = plist(url.appendingPathComponent("Contents/Info.plist")),
                          info["CFBundlePackageType"] as? String == "APPL" else { return }
                    add(false)
                } else if directory == "Shared" {
                    if folder && known.contains(lower) { add(false) }
                } else if service {
                    if !folder && serviceOwned(url) { add(true) }
                } else if diagnostic {
                    if !nested && folder && name == "Retired" {
                        for sub in FileUtils.children(of: url) { consider(sub, nested: true) }
                    } else if !folder && reportOwned(url) { add(true) }
                } else if preference {
                    guard !folder, url.pathExtension == "plist" else { return }
                    let domain = url.deletingPathExtension().lastPathComponent.lowercased()
                    if directory == "ByHost" {
                        let stem = (domain as NSString).deletingPathExtension
                        if known.contains(stem), UUID(uuidString: (domain as NSString).pathExtension) != nil { add(false) }
                    } else if known.contains(domain) { add(false) }
                } else if directory == "PrivilegedHelperTools" {
                    if !folder && helpers.contains(lower) { add(false) }
                } else if directory == "receipts" {
                    if !folder && ["plist", "bom"].contains(url.pathExtension),
                       known.contains(url.deletingPathExtension().lastPathComponent.lowercased()) { add(false) }
                } else if directory == "Group Containers" {
                    if folder && known.contains(where: { lower == $0 || lower.hasSuffix("." + $0) }) { add(false) }
                } else if !nested && loc.allowVendorSubscan && folder && vendorFolders.contains(normalized) {
                    // Üretici dizininin tamamını hiçbir durumda hedef yapma.
                    for sub in FileUtils.children(of: url) where FileUtils.isDirectory(sub) { consider(sub, nested: true) }
                } else if known.contains(lower) || known.contains(where: {
                    ["savedstate", "binarycookies", "log", "shipit", "kext"].contains(url.pathExtension.lowercased())
                        && lower == $0 + "." + url.pathExtension.lowercased()
                }) {
                    add(true)
                } else if folder && loc.allowVendorSubscan && (productNames.contains(normalized)
                    || (nested && product.count >= 4 && normalized == product && !otherNames.contains(product) && !generic.contains(product))) {
                    add(false)
                }
            }
            for child in FileUtils.children(of: loc.url) { consider(child) }
        }

        let protectedDots: Set<String> = [".trash", ".ssh", ".gnupg", ".config", ".local", ".cache", ".npm",
                                          ".gradle", ".cargo", ".rustup", ".pyenv", ".nvm", ".bun", ".gemini", ".claude", ".docker"]
        for url in FileUtils.children(of: FileUtils.home) {
            let name = url.lastPathComponent.lowercased()
            guard name.hasPrefix("."), name.count >= 5, !protectedDots.contains(name),
                  productNames.contains(normalizeToken(String(name.dropFirst()))),
                  let target = try? FileUtils.Target(url, under: FileUtils.home), target.type == S_IFDIR else { continue }
            append(target, kind: "Gizli Ev Klasörü (~/)", admin: false, selected: false)
        }
        return found.sorted { $0.size > $1.size }
    }

    nonisolated private static func normalizeToken(_ s: String) -> String {
        s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
