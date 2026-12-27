import Foundation
import Darwin

enum FileUtils {
    struct FileInodeKey: Hashable, Sendable {
        let dev: dev_t
        let ino: ino_t
    }

    static let fm = FileManager.default
    static var home: URL { fm.homeDirectoryForCurrentUser }
    static var library: URL { home.appendingPathComponent("Library") }

    static func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    static func isPlainPath(_ url: URL) -> Bool {
        url.isFileURL && url.path.hasPrefix("/") && !url.path.utf8.contains(0)
            && !url.pathComponents.contains("..") && !url.pathComponents.contains(".")
    }

    static func isBelow(_ url: URL, root: URL) -> Bool {
        isPlainPath(url) && isPlainPath(root) && root.path != "/" && url.path.hasPrefix(root.path + "/")
    }

    /// Darwin O_NOFOLLOW_ANY ara bileşenler dahil bütün yolu çekirdekte doğrular.
    static func directoryFD(_ url: URL) throws -> Int32 {
        guard isPlainPath(url) else { throw POSIXError(.EINVAL) }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw posixError() }
        return fd
    }

    static func isDirectory(_ url: URL) -> Bool {
        guard let fd = try? directoryFD(url) else { return false }
        close(fd)
        return true
    }

    static func checkedChildren(of url: URL) throws -> [URL] {
        let fd = try directoryFD(url)
        guard let stream = fdopendir(fd) else {
            let error = posixError()
            close(fd)
            throw error
        }
        defer { closedir(stream) }
        var result: [URL] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw posixError() }
                return result
            }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }) else { throw POSIXError(.EILSEQ) }
            if name == "." || name == ".." { continue }
            result.append(url.appendingPathComponent(name, isDirectory: false))
        }
    }

    static func children(of url: URL) -> [URL] {
        (try? checkedChildren(of: url)) ?? []
    }

    struct Target: Hashable, Sendable {
        let url: URL
        let root: URL
        let parent: FileInodeKey
        let file: FileInodeKey
        let type: mode_t
        private let birthSeconds: Int
        private let birthNanos: Int

        init(_ url: URL, under root: URL, allowLeafLink: Bool = false) throws {
            guard isBelow(url, root: root) else { throw POSIXError(.EINVAL) }
            let fd = try directoryFD(url.deletingLastPathComponent())
            defer { close(fd) }
            var dir = stat(), item = stat()
            guard fstat(fd, &dir) == 0,
                  fstatat(fd, url.lastPathComponent, &item, AT_SYMLINK_NOFOLLOW) == 0 else { throw posixError() }
            let type = item.st_mode & S_IFMT
            guard type != S_IFLNK || allowLeafLink, dir.st_dev == item.st_dev else { throw POSIXError(.ELOOP) }
            self.url = url
            self.root = root
            self.type = type
            parent = FileInodeKey(dev: dir.st_dev, ino: dir.st_ino)
            file = FileInodeKey(dev: item.st_dev, ino: item.st_ino)
            birthSeconds = item.st_birthtimespec.tv_sec
            birthNanos = item.st_birthtimespec.tv_nsec
        }

        /// Tarama ile işlem arasında dizin veya dosya değiştirilmişse yeni nesneye dokunma.
        private func verifiedParent() throws -> Int32 {
            guard isBelow(url, root: root) else { throw POSIXError(.EINVAL) }
            let fd = try directoryFD(url.deletingLastPathComponent())
            var dir = stat(), item = stat()
            guard fstat(fd, &dir) == 0, dir.st_dev == parent.dev, dir.st_ino == parent.ino,
                  fstatat(fd, url.lastPathComponent, &item, AT_SYMLINK_NOFOLLOW) == 0,
                  item.st_dev == file.dev, item.st_ino == file.ino, item.st_mode & S_IFMT == type,
                  item.st_birthtimespec.tv_sec == birthSeconds, item.st_birthtimespec.tv_nsec == birthNanos else {
                close(fd)
                throw POSIXError(.ESTALE)
            }
            return fd
        }

        var isCurrent: Bool {
            guard let fd = try? verifiedParent() else { return false }
            close(fd)
            return true
        }

        var confirmedAbsent: Bool {
            guard let fd = try? directoryFD(url.deletingLastPathComponent()) else { return false }
            defer { close(fd) }
            var status = stat()
            guard fstat(fd, &status) == 0, status.st_dev == parent.dev, status.st_ino == parent.ino else { return false }
            return fstatat(fd, url.lastPathComponent, &status, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
        }

        func remove() throws {
            let fd = try verifiedParent()
            defer { close(fd) }
            // removefileat varsayılan olarak bağları izlemez ve başka bağlama noktalarına geçmez.
            let result = type == S_IFDIR
                ? removefileat(fd, url.lastPathComponent, nil, UInt32(REMOVEFILE_RECURSIVE))
                : unlinkat(fd, url.lastPathComponent, 0)
            guard result == 0 else { throw posixError() }
            guard confirmedAbsent else { throw POSIXError(.EIO) }
        }

        func moveToTrash() throws {
            let trash = home.appendingPathComponent(".Trash", isDirectory: true)
            guard type != S_IFLNK, !isBelow(url, root: trash), url.path != trash.path else {
                throw POSIXError(.EINVAL)
            }
            // Var olan bir çöp dizini bağlantıysa Foundation'a dahi geçme.
            do {
                let trashFD = try directoryFD(trash)
                defer { close(trashFD) }
                var status = stat()
                guard fstat(trashFD, &status) == 0, status.st_uid == getuid() else { throw POSIXError(.EACCES) }
            } catch let error as POSIXError where error.code == .ENOENT {
                // İlk kullanımda Çöp Kutusu'nu macOS oluşturabilir.
            }
            let fd = try verifiedParent()
            defer { close(fd) }
            try fm.trashItem(at: url, resultingItemURL: nil)
            guard confirmedAbsent else { throw POSIXError(.EIO) }
        }
    }

    static func size(of url: URL) -> Int64 {
        var seen = Set<FileInodeKey>()
        return (try? measuredSize(of: url, seenInodes: &seen)) ?? 0
    }

    /// Erişim hatası boş bir klasörle aynı sonuç değildir. Kısmi ölçümü başka bir hedefe yansıtma.
    static func measuredSize(of url: URL, seenInodes: inout Set<FileInodeKey>) throws -> Int64 {
        let target = try Target(url, under: url.deletingLastPathComponent(), allowLeafLink: true)
        if target.type == S_IFLNK { return 0 }
        var added = Set<FileInodeKey>()
        func allocated(_ file: URL) throws -> Int64 {
            var status = stat()
            guard lstat(file.path, &status) == 0 else { throw posixError() }
            guard status.st_dev == target.file.dev else { throw POSIXError(.EXDEV) }
            guard status.st_mode & S_IFMT == S_IFREG else { return 0 }
            if status.st_nlink > 1 {
                let key = FileInodeKey(dev: status.st_dev, ino: status.st_ino)
                if seenInodes.contains(key) || !added.insert(key).inserted { return 0 }
            }
            return Int64(status.st_blocks) * 512
        }
        var total: Int64 = 0
        if target.type == S_IFDIR {
            var failure: Error?
            guard let entries = fm.enumerator(at: url, includingPropertiesForKeys: [], options: [],
                                              errorHandler: { _, error in failure = error; return false }) else {
                throw POSIXError(.EACCES)
            }
            for case let child as URL in entries { total += try allocated(child) }
            if let failure { throw failure }
        } else {
            total = try allocated(url)
        }
        guard target.isCurrent else { throw POSIXError(.ESTALE) }
        seenInodes.formUnion(added)
        return total
    }
}

extension Int64 {
    /// Dosya ve disk alanı için (Finder uyumlu, 1000 tabanlı).
    var formattedBytes: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
    /// RAM için (Etkinlik Monitörü uyumlu, 1024 tabanlı — 16 GB RAM'i 16,00 GB olarak gösterir).
    var formattedMemory: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .memory) }
}

extension Double {
    var formattedBytes: String { Int64(self).formattedBytes }
    var formattedMemory: String { Int64(self).formattedMemory }
}
