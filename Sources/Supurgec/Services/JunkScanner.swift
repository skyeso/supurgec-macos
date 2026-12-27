import Foundation
import AppKit
import Darwin

struct JunkItem: Identifiable, Hashable {
    let id = UUID()
    let target: FileUtils.Target
    let size: Int64
    let displayLabel: String?
    let owningCategoryID: String
    var selected: Bool

    var url: URL { target.url }
    var name: String { displayLabel ?? url.lastPathComponent }
}

/// Çalışan GUI uygulamalarını (`Arc`, `Zed`, `VLC`, `OBS`, `Zoom`/`us.zoom.xos` gibi kısa isimli veya özel bundle ID'li olanlar dahil)
/// ve aktif derleyici/paket yöneticisi süreçlerini (`Xcode`, `xcodebuild`, `swift`, `node`, `npm`, `bun`, `gradle`, `java`) yakalar.
struct RunningEnvironmentSnapshot: Sendable {
    let exactBundleIDs: Set<String>
    let exactAppNames: Set<String>
    let longAppTokens: Set<String>
    let activeProcessNames: Set<String>

    let processListAvailable: Bool

    static let ignoredSegmentWords: Set<String> = [
        "microsoft", "google", "system", "events", "panel", "webkit", "open", "electron", "github",
        "library", "application", "support", "logs", "state", "saved", "developer",
        "com", "org", "net", "io", "dev", "app", "apps", "us", "co", "uk", "de", "tr", "me", "ai",
        "apple", "macos", "mac", "osx", "helper", "browser", "client", "desktop", "studio", "player",
        "service", "agent", "daemon", "updater", "cache", "caches", "default", "user", "users", "data",
        "profile", "profiles", "release", "beta", "nightly", "savedstate"
    ]

    /// `~/Library/Caches`, `~/Library/Application Support` veya `~/Library/Saved Application State` altındaki klasörün
    /// şu an açık olan bir uygulamaya ait olup olmadığını kısa isimleri (`Arc`, `Zed`, `VLC`, `OBS`, `Zoom`) kaçırmadan denetler.
    func isOpenApplicationCache(entryName: String) -> Bool {
        var cleanLower = entryName.lowercased()
        if cleanLower.hasSuffix(".savedstate") {
            cleanLower = String(cleanLower.dropLast(".savedstate".count))
        } else if cleanLower.hasSuffix(".shipit") {
            cleanLower = String(cleanLower.dropLast(".shipit".count))
        }

        // 1. Tam Bundle ID veya Bundle ID alt önbellek eşleşmesi (ör. us.zoom.xos, company.thebrowser.browser, dev.zed.zed)
        if exactBundleIDs.contains(cleanLower) {
            return true
        }
        for bid in exactBundleIDs {
            if cleanLower.hasPrefix(bid + ".")
                || cleanLower.hasPrefix(bid + "-")
                || cleanLower.hasPrefix(bid + "_") {
                return true
            }
        }

        // 2. Tam normalize uygulama/paket adı eşleşmesi (2+ karakter: "arc", "zed", "vlc", "obs", "zoom", "zoomus", "code")
        let norm = JunkDefinition.normalize(cleanLower)
        guard !norm.isEmpty else { return false }
        if exactAppNames.contains(norm) {
            return true
        }

        // 3. Nokta / tire / alt çizgi / boşluk ile ayrılmış anlamlı kelime segmenti eşleşmesi
        //    (ör. "org.videolan.vlc" -> "vlc", "obs-studio" -> "obs", "zoom.us" -> "zoom")
        let rawSegments = cleanLower.components(separatedBy: CharacterSet(charactersIn: "._- "))
        for seg in rawSegments {
            let normSeg = JunkDefinition.normalize(seg)
            guard normSeg.count >= 3, !Self.ignoredSegmentWords.contains(normSeg) else { continue }
            if exactAppNames.contains(normSeg) {
                return true
            }
        }

        // 4. Uzun (≥5 karakter) özgün ürün/sağlayıcı belirteci alt dize eşleşmesi (ör. "bravesoftware", "googlechrome")
        if longAppTokens.contains(where: { tok in tok.count >= 5 && norm.contains(tok) }) {
            return true
        }

        return false
    }

    /// Süreç koruması kategoriye değil gerçek yolun bileşenlerine bağlıdır.
    func activeDevToolBlocker(forRoot path: String) -> String? {
        guard processListAvailable else { return "Süreç listesi okunamadı" }
        let path = path.lowercased()
        let parts = Set(path.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let groups: [(paths: Set<String>, tools: [String])] = [
            (["xcode", "xcodebuild", "deriveddata", "coresimulator", "swift", "swiftpm", "clang", "sourcekit", "modulecache"],
             ["xcode", "xcodebuild", "simulator", "simctl", "swift", "swiftc", "swift-frontend", "swift-build",
              "swift-package", "swift-driver", "clang", "clang++", "sourcekitservice", "ibtoold"]),
            (["node", "nodejs", "npm", "npx", "pnpm", "yarn", "cacache", "nodegyp"], ["node", "npm", "npx", "pnpm", "yarn", "bun"]),
            (["gradle", "gradlew", "java", "kotlin", "jvm"], ["gradle", "gradlew", "java", "kotlin", "kotlinc"]),
            (["bun", "bunx"], ["bun", "bunx"]),
            (["pip", "pip3", "uv"], ["pip", "pip3", "uv"]),
            (["huggingface"], ["python", "python3"])
        ]
        for group in groups where !group.paths.isDisjoint(with: parts) {
            if group.paths.contains("xcode") && !exactBundleIDs.isDisjoint(with: ["com.apple.dt.xcode", "com.apple.iphonesimulator"]) {
                return "Xcode"
            }
            if let active = group.tools.first(where: activeProcessNames.contains) { return active }
        }
        return nil
    }
}

struct JunkCategory: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    var items: [JunkItem]

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedSize: Int64 { items.reduce(0) { $0 + ($1.selected ? $1.size : 0) } }
    var allSelected: Bool { !items.isEmpty && items.allSatisfy(\.selected) }
    var anySelected: Bool { items.contains(where: \.selected) }
}

struct JunkDefinition: Sendable {
    enum Mode: Sendable { case children, whole, appSupportSafeCaches }

    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let defaultSelected: Bool
    let roots: [String]
    var mode: Mode = .children

    /// Sistem ve iCloud servislerinin bozulmaması için ~/Library/Caches altında dokunulmayacak korumalı öğeler.
    static let protectedCacheNames: Set<String> = [
        "com.eso.supurgec", "com.eso.pristine", ".DS_Store", ".localized",
        "CloudKit", "FamilyCircle", "com.apple.HomeKit", "com.apple.bird",
        "com.apple.nsurlsessiond", "com.apple.ap.adprivacyd", "com.apple.akd",
        "com.apple.icloud.fmfd", "com.apple.PassKit"
    ]

    /// ~/Library/Application Support altında ASLA taranmayacak macOS sistem klasörleri.
    static let protectedAppSupportVendors: Set<String> = [
        "apple", "addressbook", "callhistorydb", "callhistorytransactions",
        "clouddocs", "coreparsec", "dock", "fileprovider", "icdd", "knowledge",
        "mobilesync", "syncservices", "crashreporter", "animoji", "stickers"
    ]

    /// Yalnızca %100 geçici ve silindiğinde şifre/oturum/ayar kaybı yaratmayan alt önbellek klasör adları.
    static let safeCacheFolderNames: Set<String> = [
        "cache", "code cache", "gpucache", "dawncache", "dawnwebgpucache",
        "dawngraphitecache", "grshadercache", "shadercache", "media cache",
        "cacheddata", "cachedextensionvsixs", "persistentcache"
    ]

    /// İzin tarama ve temizlikte aynı sabit kategori tanımından türetilir.
    func permits(_ target: FileUtils.Target) -> Bool {
        let url = target.url
        let name = url.lastPathComponent
        guard id != "trash", !Self.protectedCacheNames.contains(name),
              target.type == S_IFREG || target.type == S_IFDIR else { return false }
        for relative in roots {
            let root = FileUtils.home.appendingPathComponent(relative, isDirectory: true)
            switch mode {
            case .whole:
                if url.path == root.path && target.root.path == root.deletingLastPathComponent().path
                    && target.type == S_IFDIR { return true }
            case .children:
                guard target.root.path == root.path, url.deletingLastPathComponent().path == root.path else { continue }
                if id == "userCache", name.lowercased().hasPrefix("com.apple."), name != "com.apple.dt.Xcode" { return false }
                return true
            case .appSupportSafeCaches:
                guard target.root.path == root.path, FileUtils.isBelow(url, root: root), target.type == S_IFDIR else { continue }
                let parts = url.pathComponents.dropFirst(root.pathComponents.count).map { $0.lowercased() }
                guard parts.count >= 2, let owner = parts.first, !owner.hasPrefix("com.apple."),
                      !Self.protectedAppSupportVendors.contains(owner), !parts.contains(where: { $0.hasPrefix(".") }) else { return false }
                if parts.count <= 4 && Self.safeCacheFolderNames.contains(name.lowercased()) { return true }
                return (3...5).contains(parts.count) && parts.suffix(2).elementsEqual(["service worker", "cachestorage"])
            }
        }
        return false
    }

    func blocker(for url: URL, env: RunningEnvironmentSnapshot) -> String? {
        let components = url.pathComponents.dropFirst(FileUtils.home.pathComponents.count)
        if let tool = env.activeDevToolBlocker(forRoot: components.joined(separator: "/")) { return tool }
        if id == "mail", env.exactBundleIDs.contains("com.apple.mail") { return "Mail" }
        return components.first { env.isOpenApplicationCache(entryName: $0) }
    }

    func collect(env: RunningEnvironmentSnapshot) -> (items: [JunkItem], failures: [String]) {
        var seen = Set<FileUtils.FileInodeKey>()
        var items: [JunkItem] = []
        var failures: [String] = []

        func add(_ target: FileUtils.Target) {
            guard id == "trash" || permits(target) else { return }
            let url = target.url
            do {
                let size = try FileUtils.measuredSize(of: url, seenInodes: &seen)
                guard size > (mode == .appSupportSafeCaches ? 64 * 1024 : 0) else { return }
                let blocked = id == "trash" ? nil : blocker(for: url, env: env)
                let label = mode == .appSupportSafeCaches
                    ? url.pathComponents.dropFirst(target.root.pathComponents.count).joined(separator: " › ")
                    : url.lastPathComponent
                items.append(JunkItem(target: target, size: size,
                                      displayLabel: blocked.map { "\(label) (\($0) · korundu)" } ?? label,
                                      owningCategoryID: id, selected: defaultSelected && blocked == nil))
            } catch { failures.append(url.path) }
        }

        func candidate(_ url: URL, root: URL) -> FileUtils.Target? {
            do { return try FileUtils.Target(url, under: root) }
            catch let error as POSIXError where error.code == .ENOENT || error.code == .ELOOP { return nil }
            catch { failures.append(url.path); return nil }
        }

        func visit(_ dir: URL, root: URL, depth: Int) {
            let entries: [URL]
            do { entries = try FileUtils.checkedChildren(of: dir) }
            catch let error as POSIXError where error.code == .ENOENT { return }
            catch { failures.append(dir.path); return }
            for url in entries {
                let name = url.lastPathComponent.lowercased()
                guard let target = candidate(url, root: root) else { continue }
                if mode == .children { add(target); continue }
                guard target.type == S_IFDIR, !name.hasPrefix(".") else { continue }
                if depth == 0 && (name.hasPrefix("com.apple.") || Self.protectedAppSupportVendors.contains(name)) { continue }
                if depth > 0 && Self.safeCacheFolderNames.contains(name) {
                    add(target)
                } else if depth > 0 && name == "service worker" {
                    if let storage = candidate(url.appendingPathComponent("CacheStorage"), root: root) {
                        add(storage)
                    }
                } else if depth < 3 {
                    visit(url, root: root, depth: depth + 1)
                }
            }
        }

        if id == "trash" {
            let trash = TrashService.snapshot()
            failures = trash.failures
            trash.entries.forEach(add)
        } else {
            for relative in roots {
                let root = FileUtils.home.appendingPathComponent(relative, isDirectory: true)
                if mode == .whole {
                    if let target = candidate(root, root: root.deletingLastPathComponent()) { add(target) }
                } else { visit(root, root: root, depth: 0) }
            }
        }
        return (items.sorted { $0.size > $1.size }, failures)
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    static let all: [JunkDefinition] = [
        .init(id: "userCache", title: "Kullanıcı Önbelleği",
              subtitle: "Uygulamaların ~/Library/Caches altında biriktirdiği geçici dosyalar. Açık uygulamalar ve sistem servisleri korunur.",
              icon: "archivebox.fill", defaultSelected: true, roots: ["Library/Caches"]),
        .init(id: "appSupportCache", title: "Uygulama İçi Gizli Önbellekler",
              subtitle: "Tarayıcı, Discord, Spotify, VS Code gibi uygulamaların Application Support altındaki geçici GPU, Kod ve Service Worker önbellekleri. Şifre ve oturumlara dokunulmaz; açık uygulamalar korunur.",
              icon: "square.stack.3d.down.right.fill", defaultSelected: true, roots: ["Library/Application Support"],
              mode: .appSupportSafeCaches),
        .init(id: "logs", title: "Kullanıcı Günlükleri",
              subtitle: "Uygulamaların yazdığı günlük (log) ve eski tanılama dosyaları.",
              icon: "doc.text.fill", defaultSelected: true, roots: ["Library/Logs"]),
        .init(id: "xcode", title: "Xcode Çöpü",
              subtitle: "DerivedData, eski iOS cihaz destek dosyaları ve simülatör önbellekleri.",
              icon: "hammer.fill", defaultSelected: true,
              roots: ["Library/Developer/Xcode/DerivedData",
                      "Library/Developer/Xcode/iOS DeviceSupport",
                      "Library/Developer/CoreSimulator/Caches"]),
        .init(id: "dev", title: "Geliştirici Paket Önbellekleri",
              subtitle: "npm, Gradle, pip, bun ve benzeri paket yöneticilerinin indirme önbellekleri.",
              icon: "chevron.left.forwardslash.chevron.right", defaultSelected: true,
              roots: [".npm/_cacache", ".gradle/caches", ".cache/pip", ".cache/huggingface/xet", ".bun/install/cache"],
              mode: .whole),
        .init(id: "savedState", title: "Kaydedilmiş Pencere Durumları",
              subtitle: "Kapatılan uygulamaların eski pencere konumlarını tutan geçici durum dosyaları.",
              icon: "macwindow", defaultSelected: true, roots: ["Library/Saved Application State"]),
        .init(id: "mail", title: "Yerel Mail Ekleri",
              subtitle: "Mail uygulamasının önbelleğe indirdiği ek kopyaları. Orijinalleri posta sunucunuzda durur.",
              icon: "envelope.fill", defaultSelected: false,
              roots: ["Library/Containers/com.apple.mail/Data/Library/Mail Downloads"]),
        .init(id: "trash", title: "Çöp Kutusu",
              subtitle: "Çöp Kutusu'ndaki öğeler kalıcı olarak silinir.",
              icon: "trash.fill", defaultSelected: false, roots: [".Trash"]),
    ]
}

@MainActor
final class JunkScanner: ObservableObject {
    enum Phase { case idle, scanning, results, cleaning, done }

    @Published var phase: Phase = .idle
    @Published var categories: [JunkCategory] = []
    @Published var currentPath = ""
    @Published var cleanedBytes: Int64 = 0
    @Published var skippedNotice: String? = nil
    @Published private(set) var failedTargets: [String] = []
    @Published private(set) var scanFailures: [String] = []
    private let includeTrash: Bool

    init(includeTrash: Bool = true) { self.includeTrash = includeTrash }

    var selectedSize: Int64 { categories.reduce(0) { $0 + $1.selectedSize } }
    var totalSize: Int64 { categories.reduce(0) { $0 + $1.totalSize } }

    /// Açık GUI uygulamalarının tam `bundleIdentifier`, kısa/uzun ad ve paket adlarını + aktif CLI derleyici/paket süreçlerini toplar.
    static func captureRunningEnvironment() async -> RunningEnvironmentSnapshot {
        let guiMeta: [(bid: String?, localized: String?, bundleName: String?, execName: String?)] = NSWorkspace.shared.runningApplications.compactMap { app in
            let bURL = app.bundleURL
            guard bURL?.path.hasPrefix("/System/Library/") != true,
                  app.executableURL?.path.hasPrefix("/System/Library/") != true,
                  bURL?.pathExtension.lowercased() != "xpc" else { return nil }
            let bName = bURL?.deletingPathExtension().lastPathComponent
            let eName = app.executableURL?.lastPathComponent
            return (app.bundleIdentifier, app.localizedName, bName, eName)
        }

        return await Task.detached(priority: .userInitiated) {
            var exactBundleIDs: Set<String> = ["com.eso.supurgec", "com.apple.finder", "com.apple.dock"]
            var exactNames: Set<String> = ["supurgec", "antigravity", "finder", "dock"]
            var longTokens: Set<String> = ["supurgec", "antigravity"]

            let genericWords = RunningEnvironmentSnapshot.ignoredSegmentWords

            for m in guiMeta {
                if let bid = m.bid?.lowercased(), !bid.isEmpty {
                    exactBundleIDs.insert(bid)
                    // Özel bilinen paket kimliği -> Application Support klasör eşlemeleri
                    if bid == "com.microsoft.vscode" || bid == "com.microsoft.vscodeinsiders" {
                        exactNames.insert("code")
                    } else if bid == "company.thebrowser.browser" {
                        exactNames.insert("arc")
                    } else if bid == "us.zoom.xos" {
                        exactNames.insert("zoom")
                        exactNames.insert("zoomus")
                    } else if bid == "com.obsproject.obs-studio" {
                        exactNames.insert("obs")
                        exactNames.insert("obsstudio")
                    }

                    let parts = bid.split(separator: ".").map(String.init)
                    if let last = parts.last {
                        let normLast = JunkDefinition.normalize(last)
                        if normLast.count >= 2 && !genericWords.contains(normLast) {
                            exactNames.insert(normLast)
                            if normLast.count >= 5 { longTokens.insert(normLast) }
                        }
                    }
                    if parts.count >= 3 {
                        let vendor = JunkDefinition.normalize(parts[1])
                        if vendor.count >= 5 && !genericWords.contains(vendor) {
                            longTokens.insert(vendor)
                        }
                    }
                }

                for candidate in [m.localized, m.bundleName, m.execName] {
                    guard let raw = candidate, !raw.isEmpty else { continue }
                    let norm = JunkDefinition.normalize(raw)
                    if norm.count >= 2 && !genericWords.contains(norm) {
                        exactNames.insert(norm)
                        if norm.count >= 5 { longTokens.insert(norm) }
                    }
                    // İlk kelime (ör. "Brave Browser" -> "brave", "OBS Studio" -> "obs", "Arc" -> "arc")
                    let words = raw.split(separator: " ").map(String.init)
                    if let first = words.first {
                        let normFirst = JunkDefinition.normalize(first)
                        if normFirst.count >= 3 && !genericWords.contains(normFirst) {
                            exactNames.insert(normFirst)
                            if normFirst.count >= 5 { longTokens.insert(normFirst) }
                        }
                    }
                    for w in words {
                        let nw = JunkDefinition.normalize(w)
                        if nw.count >= 5 && !genericWords.contains(nw) {
                            longTokens.insert(nw)
                        }
                    }
                }
            }

            // Aktif süreç tablosu (Xcode, xcodebuild, swift, node, npm, bun, gradle, java vb.)
            let ps = Shell.run("/bin/ps", ["-axo", "comm="])
            let psOut = ps.output
            var procSet = Set<String>()
            procSet.reserveCapacity(256)
            for line in psOut.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                let base = (trimmed as NSString).lastPathComponent.lowercased()
                if !base.isEmpty {
                    procSet.insert(base)
                }
            }

            return RunningEnvironmentSnapshot(
                exactBundleIDs: exactBundleIDs,
                exactAppNames: exactNames,
                longAppTokens: longTokens,
                activeProcessNames: procSet,
                processListAvailable: ps.status == 0 && !procSet.isEmpty
            )
        }.value
    }

    func scan() async {
        guard phase != .scanning && phase != .cleaning else { return }
        phase = .scanning
        skippedNotice = nil
        failedTargets = []
        scanFailures = []
        cleanedBytes = 0
        SystemMonitor.shared.beginTask("Sistem Çöpü taranıyor…")
        categories = []
        let env = await Self.captureRunningEnvironment()

        if !env.processListAvailable { scanFailures.append("Süreç listesi okunamadı, önbellekler korunuyor.") }
        for def in JunkDefinition.all where includeTrash || def.id != "trash" {
            currentPath = "~/" + (def.roots.first ?? "")
            SystemMonitor.shared.updateTask("Taranıyor: \(def.title)…")
            let (items, failures) = await Task.detached(priority: .userInitiated) { def.collect(env: env) }.value
            scanFailures.append(contentsOf: failures)
            if !items.isEmpty {
                categories.append(JunkCategory(id: def.id, title: def.title, subtitle: def.subtitle,
                                               icon: def.icon, items: items))
            }
        }
        currentPath = ""
        SystemMonitor.shared.endTask(scanFailures.isEmpty ? "✓ Çöp taraması tamamlandı" : "⚠️ Bazı dizinler okunamadı")
        phase = .results
    }

    func clean(confirmedTrashIDs: Set<UUID> = []) async {
        guard phase == .results else { return }
        let selected = categories.flatMap { $0.items.filter(\.selected) }.filter {
            $0.owningCategoryID != "trash" || (includeTrash && confirmedTrashIDs.contains($0.id))
        }
        guard !selected.isEmpty else { return }
        phase = .cleaning
        cleanedBytes = 0
        SystemMonitor.shared.beginTask("Gereksiz dosyalar temizleniyor…")
        var skipped: [String] = []
        var failed: [String] = []
        var live = await Self.captureRunningEnvironment()
        var refreshed = ContinuousClock.now
        let trash = await Task.detached(priority: .userInitiated) {
            selected.contains { $0.owningCategoryID == "trash" } ? TrashService.snapshot() : TrashService.Snapshot()
        }.value
        let allowedTrash = Set(trash.entries)
        failed.append(contentsOf: trash.failures)
        var freed: Int64 = 0
        for item in selected {
            guard let definition = JunkDefinition.all.first(where: { $0.id == item.owningCategoryID }) else {
                failed.append(item.url.path)
                continue
            }
            if definition.id == "trash" {
                guard includeTrash, confirmedTrashIDs.contains(item.id), allowedTrash.contains(item.target) else {
                    failed.append(item.url.path)
                    continue
                }
            } else {
                if live.processListAvailable && ContinuousClock.now - refreshed >= .seconds(1) {
                    live = await Self.captureRunningEnvironment()
                    refreshed = .now
                }
                guard definition.permits(item.target) else { failed.append(item.url.path); continue }
                if let blocked = definition.blocker(for: item.url, env: live) {
                    skipped.append(blocked)
                    continue
                }
            }
            currentPath = item.url.path
            let success = await Task.detached(priority: .userInitiated) {
                do { try item.target.remove(); return true }
                catch { return false }
            }.value
            // Erişilemeyen veya yarım kalan hedefin boyutunu temizlenmiş kabul etme.
            if success { freed += item.size } else { failed.append(item.url.path) }
        }
        var notices: [String] = []
        if !skipped.isEmpty {
            notices.append("\(skipped.count) öğe korundu (\(Set(skipped).sorted().prefix(4).joined(separator: ", "))).")
        }
        if !failed.isEmpty {
            notices.append("\(failed.count) hedef silinemedi veya doğrulanamadı. \(failed.prefix(3).joined(separator: ", "))")
        }
        failedTargets = failed
        skippedNotice = notices.isEmpty ? nil : notices.joined(separator: "\n")
        cleanedBytes = freed
        currentPath = ""
        categories = []
        SystemMonitor.shared.endTask(notices.isEmpty ? "✓ \(freed.formattedBytes) temizlendi" : "⚠️ Bazı öğeler atlandı")
        phase = .done
    }

    func setCategory(_ id: String, selected: Bool) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        for j in categories[i].items.indices { categories[i].items[j].selected = selected }
    }

    func reset() {
        guard phase != .cleaning && phase != .scanning else { return }
        phase = .idle
        categories = []
        cleanedBytes = 0
        skippedNotice = nil
        scanFailures = []
        failedTargets = []
    }
}
