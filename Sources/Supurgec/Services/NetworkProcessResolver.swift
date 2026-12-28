import Foundation

/// Trafik için süreç kimliği (sayaç) ve ana paket (satır) ayrı tutulur.
struct NetworkProcessResolver: Sendable {
    typealias App = OptimizationModel.RunningAppMeta

    struct Owner: Sendable {
        let processKey: String
        let name: String
        let bundlePath: String?
        let isSystem: Bool

        var groupKey: String { bundlePath.map { "app:" + $0 } ?? processKey }
    }

    private struct Entry: Sendable {
        let info: ProcessIdentity.Info
        let processName: String
        let owner: Owner
    }

    private var cache: [pid_t: Entry] = [:]
    private let info: @Sendable (pid_t) -> ProcessIdentity.Info?
    private let executable: @Sendable (pid_t) -> String?

    init(info: @escaping @Sendable (pid_t) -> ProcessIdentity.Info? = { ProcessIdentity.info(for: $0) },
         executable: @escaping @Sendable (pid_t) -> String? = { ProcessIdentity.executablePath(for: $0) }) {
        self.info = info
        self.executable = executable
    }

    mutating func retainOnly(_ pids: Set<pid_t>) {
        cache = cache.filter { pids.contains($0.key) }
    }

    mutating func resolve(_ pid: pid_t, name: String, apps loadApps: @autoclosure () -> [App]) -> Owner {
        let stamp = info(pid)
        if let stamp, let hit = cache[pid], hit.info == stamp, hit.processName == name {
            return hit.owner
        }
        cache[pid] = nil
        let apps = loadApps()
        let path = executable(pid)
        let bundle = path.flatMap(ProcessIdentity.applicationPath(in:))
            ?? apps.first(where: { $0.pid == pid }).flatMap(Self.outerBundle)
            ?? helperBundle(pid: pid, name: name, path: path, stamp: stamp, apps: apps)
        let key = stamp.map { "pid:\(pid):\($0.seconds):\($0.microseconds)" } ?? "unknown:\(pid):\(name)"
        let owner: Owner
        if let bundle {
            let title = apps.first { $0.bundlePath == bundle }?.name
                ?? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
            owner = Owner(processKey: key, name: title, bundlePath: bundle,
                          isSystem: bundle.hasPrefix("/System/Library/"))
        } else {
            let system = ["/System/", "/usr/libexec/", "/usr/sbin/"].contains { path?.hasPrefix($0) == true }
            owner = Owner(processKey: key, name: name, bundlePath: nil, isSystem: system || stamp?.uid == 0)
        }
        if let stamp, path != nil || bundle != nil {
            cache[pid] = Entry(info: stamp, processName: name, owner: owner)
        }
        return owner
    }

    private static func outerBundle(_ app: App) -> String? {
        guard let path = app.bundlePath, path.hasSuffix(".app") else { return nil }
        return ProcessIdentity.applicationPath(in: path) ?? path
    }

    /// WebKit/XPC yardımcıları ana paketin dışında çalışabilir. Genel servisleri
    /// yalnızca ebeveynleri bir uygulama olduğu için o uygulamaya ekleme.
    private func helperBundle(pid: pid_t, name: String, path: String?, stamp: ProcessIdentity.Info?,
                              apps: [App]) -> String? {
        let executableName = path.map { ($0 as NSString).lastPathComponent } ?? name
        let roles = ["Helper", "Renderer", "Network", "Networking", "GPU", "WebContent"]
        let helper = roles.contains {
            executableName == $0 || executableName.contains(" " + $0) || executableName.hasSuffix("." + $0)
        }
        if helper, let stamp {
            var parent = stamp.parent
            var seen: Set<pid_t> = [pid]
            while parent > 1, seen.insert(parent).inserted, seen.count <= 8 {
                if let app = apps.first(where: { $0.pid == parent }), let bundle = Self.outerBundle(app) {
                    return bundle
                }
                guard let next = info(parent), next.uid == stamp.uid else { break }
                if let path = executable(parent), let bundle = ProcessIdentity.applicationPath(in: path) {
                    return bundle
                }
                parent = next.parent
            }
        }

        // nettop adı 15 baytta kesebilir ("Brave Browser H"). Yalnızca tek
        // bir çalışan paketle eşleşen, uygulama adını taşıyan yardımcıları kullan.
        guard path == nil, helper || name.utf8.count == 15 else { return nil }
        let matches = apps.compactMap { app -> String? in
            guard let bundle = Self.outerBundle(app), bundle == app.bundlePath else { return nil }
            let prefix = app.name + " "
            guard name.hasPrefix(prefix) else { return nil }
            let suffix = name.dropFirst(prefix.count)
            let matchesRole = roles.contains {
                suffix == $0 || suffix.hasPrefix($0 + " ")
                    || (name.utf8.count == 15 && !suffix.isEmpty && $0.hasPrefix(suffix))
            }
            return matchesRole ? bundle : nil
        }
        let unique = Set(matches)
        return unique.count == 1 ? unique.first : nil
    }
}
