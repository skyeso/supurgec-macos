import Foundation
import Darwin

enum TrashState: Equatable, Sendable {
    case loading
    case empty
    case items(count: Int, bytes: Int64, partial: Bool)
    case permissionNeeded
}

struct TrashEmptyResult: Equatable, Sendable {
    let removedCount: Int
    let failedCount: Int
    let failedNames: [String]
    let permissionDenied: Bool
    let customError: String?

    var succeededCompletely: Bool {
        !permissionDenied && failedCount == 0 && customError == nil
    }

    var userErrorMessage: String? {
        if permissionDenied {
            return "Çöp Kutusu'na erişilemedi. Tam Disk Erişimi'ni kontrol edin."
        }
        if let err = customError, !err.isEmpty {
            return "Çöp Kutusu boşaltılırken hata oluştu: \(err)"
        }
        guard failedCount > 0 else { return nil }
        let sample = failedNames.prefix(3).joined(separator: ", ")
        let more = failedCount > 3 ? " ve \(failedCount - 3) öğe daha" : ""
        let detail = sample.isEmpty ? "" : " (\(sample)\(more))"
        return "\(failedCount) öğe veya çöp dizini doğrulanamadı ya da silinemedi\(detail)."
    }
}

enum TrashService {
    static func hasFullDiskAccess() -> Bool {
        FileUtils.isDirectory(FileUtils.home.appendingPathComponent(".Trash"))
    }

    struct Snapshot {
        var entries: [FileUtils.Target] = []
        var failures: [String] = []
        var canReadHome = false
    }

    /// Önce çekirdeğin önbelleğindeki bağlama tablosunu oku. Ağ disklerini sorgulama.
    private static func localVolumes() throws -> [URL] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { throw POSIXError(.EIO) }
        var mounts = Array(repeating: statfs(), count: Int(count) + 16)
        let filled = mounts.withUnsafeMutableBufferPointer {
            getfsstat($0.baseAddress, Int32($0.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard filled > 0, filled < mounts.count else { throw POSIXError(.EIO) }
        var result: [URL] = []
        for var mount in mounts.prefix(Int(filled)) where mount.f_flags & UInt32(MNT_LOCAL) != 0 {
            let path = withUnsafeBytes(of: &mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard path.hasPrefix("/Volumes/"), path.split(separator: "/").count == 2 else { continue }
            result.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        return result
    }

    static func snapshot() -> Snapshot {
        var result = Snapshot()
        var visited = Set<FileUtils.FileInodeKey>()
        func scan(_ dir: URL, home: Bool) {
            do {
                let fd = try FileUtils.directoryFD(dir)
                defer { close(fd) }
                var status = stat()
                guard fstat(fd, &status) == 0, status.st_uid == getuid() else { throw POSIXError(.EACCES) }
                let key = FileUtils.FileInodeKey(dev: status.st_dev, ino: status.st_ino)
                guard visited.insert(key).inserted else { return }
                let children = try FileUtils.checkedChildren(of: dir)
                if home { result.canReadHome = true }
                for child in children where child.lastPathComponent != ".DS_Store" {
                    // Çöp içindeki bağlantının kendisini silebiliriz, hedefini izlemeyiz.
                    guard let entry = try? FileUtils.Target(child, under: dir, allowLeafLink: true),
                          entry.parent == key else {
                        result.failures.append(child.path)
                        continue
                    }
                    result.entries.append(entry)
                }
            } catch let error as POSIXError where !home && error.code == .ENOENT {
                // Bu kullanıcı harici diskte henüz Çöp Kutusu oluşturmamış.
            } catch {
                result.failures.append(dir.path)
            }
        }

        scan(FileUtils.home.appendingPathComponent(".Trash"), home: true)
        do {
            for volume in try localVolumes() {
                guard FileUtils.isDirectory(volume),
                      let values = try? volume.resourceValues(forKeys: [.volumeIsLocalKey]),
                      values.volumeIsLocal == true else {
                    result.failures.append(volume.path)
                    continue
                }
                scan(volume.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true), home: false)
            }
        } catch { result.failures.append("/Volumes") }
        return result
    }

    static func inspect() async -> TrashState {
        await Task.detached(priority: .utility) { () -> TrashState in
            let scan = snapshot()
            guard !scan.entries.isEmpty else { return scan.failures.isEmpty ? .empty : .permissionNeeded }
            var seen = Set<FileUtils.FileInodeKey>()
            var bytes: Int64 = 0
            var partial = !scan.failures.isEmpty
            for entry in scan.entries {
                do { bytes += try FileUtils.measuredSize(of: entry.url, seenInodes: &seen) }
                catch { partial = true }
            }
            return .items(count: scan.entries.count, bytes: bytes, partial: partial)
        }.value
    }

    static func empty() async -> TrashEmptyResult {
        await Task.detached(priority: .userInitiated) {
            let scan = snapshot()
            var removed = 0
            var failed = scan.failures
            for entry in scan.entries {
                do {
                    try entry.remove()
                    removed += 1
                } catch { failed.append(entry.url.lastPathComponent) }
            }
            return TrashEmptyResult(removedCount: removed, failedCount: failed.count, failedNames: failed,
                                    permissionDenied: !scan.canReadHome && scan.entries.isEmpty, customError: nil)
        }.value
    }
}
