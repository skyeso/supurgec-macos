import Foundation
import Darwin
import CryptoKit

enum DarwinHost {
    // Tek gönderme hakkı süreç ömrü boyunca tüm host_statistics çağrılarına yeter.
    static let port = mach_host_self()
}

enum Shell {
    static let sudoersPath = "/private/etc/sudoers.d/supurgec"
    struct AppleScriptOutcome: Sendable {
        let stringValue: String?
        let errorMessage: String?
        let errorNumber: Int?
    }

    @discardableResult
    static func run(_ launchPath: String, _ args: [String]) -> (status: Int32, output: String) {
        run(Process(), launchPath, args)
    }

    /// Liste taraması iptal edildiğinde çalışan ps/nettop komutunu da sonlandır.
    static func runCancellable(_ launchPath: String, _ args: [String]) async -> (status: Int32, output: String) {
        let process = Process()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return (-1, "") }
            return run(process, launchPath, args, cancellable: true)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private static func run(_ p: Process, _ launchPath: String, _ args: [String],
                            cancellable: Bool = false) -> (status: Int32, output: String) {
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        // İptal, isRunning true olmadan hemen önce gelmiş olabilir.
        if cancellable && Task.isCancelled && p.isRunning { p.terminate() }
        do {
            let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch {
            try? pipe.fileHandleForReading.close()
            if p.isRunning { p.terminate() }
            return (-1, error.localizedDescription)
        }
    }

    /// Kabuk için tek tırnakla güvenli alıntılama.
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Yönetici parolası isteyerek komut çalıştırır (asenkron — `@MainActor`'ı dondurmaz).
    static func runAsAdminAsync(_ command: String) async -> (ok: Bool, cancelled: Bool, output: String) {
        let out = await appleScriptAsync("""
            on run argv
                do shell script (item 1 of argv) with administrator privileges without altering line endings
            end run
            """, arguments: [command])
        if let err = out.errorMessage {
            let isCancelled = (out.errorNumber == -128)
                || err.localizedCaseInsensitiveContains("user canceled")
                || err.localizedCaseInsensitiveContains("kullanıcı vazgeçti")
            return (false, isCancelled, err)
        }
        return (true, false, out.stringValue ?? "")
    }

    /// Tek seferlik parola kurulumuyla RAM boşaltır:
    /// 1) Önce kullanıcı alanı bellek baskısı darbesiyle (inactive sayfaları sıkıştırıcıya iterek) ve malloc/URLCache
    ///    temizliğiyle pasif uygulama sayfalarını sıkıştırır.
    /// 2) Ardından çekirdek disk/dosya/purgeable önbelleklerini (/usr/sbin/purge) tamamen boşaltır.
    static func freeRAMPasswordlessOrSetup() async -> Bool {
        URLCache.shared.removeAllCachedResponses()
        let fast = await Task.detached(priority: .userInitiated) { () -> Bool in
            Self.reclaimInactivePagesPulse()
            let r = Self.run("/usr/bin/sudo", ["-n", "/usr/sbin/purge"])
            if r.status == 0 {
                usleep(250_000)
                return true
            }
            return false
        }.value
        if fast { return true }
        let ok = await installHelperAndRun(afterInstallCommand: "/usr/sbin/purge")
        if ok {
            await Task.detached(priority: .userInitiated) {
                Self.reclaimInactivePagesPulse()
                _ = Self.run("/usr/bin/sudo", ["-n", "/usr/sbin/purge"])
                usleep(250_000)
            }.value
        }
        return ok
    }

    /// Pasif (inactive) anonim bellek sayfalarını macOS VM sıkıştırıcısına (compressor) aktarmak ve
    /// boşta bekleyen önbellek sayfalarını tahliye etmek için kısa süreli (~180ms) güvenli bellek darbesi uygular.
    nonisolated private static func reclaimInactivePagesPulse() {
        malloc_zone_pressure_relief(nil, 0)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(DarwinHost.port, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }
        let pageSize = Int(sysconf(_SC_PAGESIZE))
        let inactiveBytes = Int64(stats.inactive_count) * Int64(pageSize)
        let freeBytes = Int64(stats.free_count) * Int64(pageSize)
        // Yalnızca kayda değer pasif bellek varsa, güvenli bir dilimi (en fazla 1.5 GB) hızla dokunup serbest bırak
        let targetBytes = min(max(inactiveBytes / 2, freeBytes / 2), 1536 * 1024 * 1024)
        guard targetBytes >= 128 * 1024 * 1024 else { return }

        let chunkSize = 64 * 1024 * 1024
        let chunkCount = max(1, Int(targetBytes) / chunkSize)
        var chunks: [UnsafeMutableRawPointer] = []
        chunks.reserveCapacity(chunkCount)

        for _ in 0..<chunkCount {
            guard let ptr = mmap(nil, chunkSize, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                  ptr != MAP_FAILED else { break }
            let bytePtr = ptr.assumingMemoryBound(to: UInt8.self)
            var offset = 0
            while offset < chunkSize {
                bytePtr[offset] = 1
                offset += pageSize
            }
            chunks.append(ptr)
        }
        for ptr in chunks {
            munmap(ptr, chunkSize)
        }
        malloc_zone_pressure_relief(nil, 0)
    }

    /// Tek seferlik parola kurulumuyla DNS önbelleğini temizler.
    static func flushDNSPasswordlessOrSetup() async -> Bool {
        let fast = await Task.detached(priority: .userInitiated) { () -> Int32 in
            let r1 = Self.run("/usr/bin/sudo", ["-n", "/usr/bin/dscacheutil", "-flushcache"])
            let r2 = Self.run("/usr/bin/sudo", ["-n", "/usr/bin/killall", "-HUP", "mDNSResponder"])
            return (r1.status == 0 && r2.status == 0) ? 0 : 1
        }.value
        if fast == 0 { return true }
        return await installHelperAndRun(afterInstallCommand: "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder")
    }

    // Bu nonisolated asenkron işlevler genel yürütücüde çalışır. İptal bilgisini
    // koparmamak için soket isteğini ayrı bir Task.detached içine koyma.
    // sudo -n bir sudo seçeneğidir. Kural ve Process.arguments aynı sabit komuttan türetilir.
    enum FanInvocation: CaseIterable {
        case serve, ping, auto

        var arguments: [String] {
            switch self {
            case .serve: return ["--serve"]
            case .ping: return ["--smc-fan", "ping"]
            case .auto: return ["--smc-fan", "auto"]
            }
        }

        var sudoArguments: [String] { ["-n", SMCBridge.helperPath] + arguments }
        var rule: String { ([SMCBridge.helperPath] + arguments).joined(separator: " ") }
    }

    private static func installedFanHelper() -> FanCommandResult {
        let ping = run("/usr/bin/sudo", FanInvocation.ping.sudoArguments)
        if ping.status == 2 { return .noSMC }
        guard ping.status == 0, ping.output == SMCBridge.helperBuild + "\n" ||
                ping.output == SMCBridge.helperBuild + "\r\n" else { return .incompatible }
        return .ok
    }

    private static func prepareFanDaemon() async -> FanCommandResult {
        let legacy = FanDaemon.legacyRunning()
        let response = FanDaemon.send("ping", timeoutSeconds: 2)
        if response == SMCBridge.pong && !legacy { return .ok }
        if response == FanCommandResult.noSMC.rawValue && !legacy { return .noSMC }
        guard !Task.isCancelled else { return .transport }

        if response == nil && !legacy {
            // Çalışan sürüm yoksa önce diskteki yardımcıyı dene. Ping izni tek
            // başına --serve iznini kanıtlamaz. Eski kuralı bir kez yenile.
            let installed = installedFanHelper()
            if installed == .noSMC { return .noSMC }
            if installed == .ok && FanDaemon.start() { return .ok }
        }

        guard !Task.isCancelled, await installHelperAndRun(afterInstallCommand: "/usr/bin/true") else { return .setup }
        guard !Task.isCancelled else { return .transport }
        let installed = installedFanHelper()
        guard installed == .ok else { return installed }
        guard !FanDaemon.legacyRunning() else { return .incompatible }
        return FanDaemon.start() ? .ok : .start
    }

    static func runSMCFanCommandPasswordlessOrSetup(args: [String]) async -> FanCommandResult {
        guard !Task.isCancelled else { return .transport }
        let status = await prepareFanDaemon()
        guard status == .ok else { return status }
        guard !Task.isCancelled, let reply = FanDaemon.send(args.joined(separator: " ")) else { return .transport }
        return FanCommandResult(rawValue: reply) ?? .incompatible
    }

    /// Acil durum ve kapanışta parola penceresi açma. Otomatik dönüşü SMC'den yeniden doğrula.
    static func restoreAutomaticFans(force: Bool) async -> Bool {
        if !force, SMCBridge.manualLock() == false { return true }
        if FanDaemon.send("auto", timeoutSeconds: 3) == "OK" { return true }
        guard !Task.isCancelled else { return false }
        if FileManager.default.isExecutableFile(atPath: SMCBridge.helperPath) {
            let result = run("/usr/bin/sudo", FanInvocation.auto.sudoArguments)
            if result.status == 0 && SMCBridge.manualLock() == false { return true }
        }
        // v8 kurulumunda eski ikiliyi sudo ile yeniden çalıştırma.
        return FanDaemon.restoreLegacyFans() || SMCBridge.manualLock() == false
    }

    @MainActor private static var changingAuthorization = false

    @MainActor
    private static func installHelperAndRun(afterInstallCommand: String) async -> Bool {
        guard !changingAuthorization, !Task.isCancelled else { return false }
        changingAuthorization = true
        defer { changingAuthorization = false }
        return await configureHelper(afterInstallCommand: afterInstallCommand)
    }

    @MainActor
    static func revokeHelperAuthorization() async -> Bool {
        guard !changingAuthorization else { return false }
        changingAuthorization = true
        defer { changingAuthorization = false }
        return await configureHelper(afterInstallCommand: nil)
    }

    /// Kurulum ve eski sürümün kaldırılması aynı doğrulanmış ikiliyi kullanır.
    /// Geçici dosyalar hedefle aynı dosya sisteminde ve root'un denetiminde kalır.
    private static func configureHelper(afterInstallCommand: String?) async -> Bool {
        guard let executable = Bundle.main.executableURL, getuid() > 0,
              let image = try? Data(contentsOf: executable) else { return false }
        let digest = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        let helper = SMCBridge.helperPath
        let directory = URL(fileURLWithPath: helper).deletingLastPathComponent().path
        let rules = "/private/etc/sudoers.d"
        let fanRules = FanInvocation.allCases.map(\.rule).joined(separator: ", ")
        let rule = "#\(getuid()) ALL=(root) NOPASSWD: /usr/sbin/purge \"\", /usr/bin/dscacheutil -flushcache, /usr/bin/killall -HUP mDNSResponder, \(fanRules)"
        let legacy = quote("/usr/local/libexec/supurgec-smc-helper --serve( --owner-uid [0-9]+)?")
        var steps = [
            "set -eu", "umask 077", "export PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "if [ ! -d \(directory) ]; then /bin/mkdir -m 0755 \(directory); fi",
            "for dir in \(directory) \(rules); do [ -d \"$dir\" ]; [ ! -L \"$dir\" ]; [ \"$(/usr/bin/stat -f %u \"$dir\")\" = 0 ]; [ $((0$(/usr/bin/stat -f %Lp \"$dir\") & 022)) -eq 0 ]; done",
            "tmpRule=''", "tmpHelper=''",
            "trap 'rc=$?; trap - EXIT; if [ -n \"$tmpRule\" ]; then /bin/rm -f \"$tmpRule\"; fi; if [ -n \"$tmpHelper\" ]; then /bin/rm -f \"$tmpHelper\"; fi; exit \"$rc\"' EXIT",
            "tmpHelper=$(/usr/bin/mktemp \(directory)/.supurgec.XXXXXXXX)",
            "/bin/cat \(quote(executable.path)) > \"$tmpHelper\"",
            "sum=$(/usr/bin/shasum -a 256 \"$tmpHelper\")",
            "[ \"$sum\" = \"\(digest)  $tmpHelper\" ]",
            "/usr/bin/codesign --force --sign - \"$tmpHelper\"",
            "/usr/sbin/chown root:wheel \"$tmpHelper\"",
            "/bin/chmod 0700 \"$tmpHelper\""
        ]
        if afterInstallCommand == nil {
            // Yeni bir --serve yarışını engelle. Durdurma başarısızsa yetkiyi geri yükle.
            steps += [
                "\"$tmpHelper\" --smc-fan auto",
                "tmpRule=$(/usr/bin/mktemp \(rules)/.supurgec.XXXXXXXX)",
                "/bin/mv -fh \(sudoersPath) \"$tmpRule\"",
                "trap 'rc=$?; trap - EXIT; if [ \"$rc\" = 0 ]; then /bin/rm -f \"$tmpRule\"; else /bin/mv -fh \"$tmpRule\" \(sudoersPath); fi; /bin/rm -f \"$tmpHelper\"; exit \"$rc\"' EXIT"
            ]
        } else {
            steps += [
                "tmpRule=$(/usr/bin/mktemp \(rules)/.supurgec.XXXXXXXX)",
                "printf '%s\\n' \(quote(rule)) > \"$tmpRule\"",
                "/usr/sbin/chown root:wheel \"$tmpRule\"",
                "/bin/chmod 0440 \"$tmpRule\"",
                "/usr/sbin/visudo -cf \"$tmpRule\"",
                "[ ! -d \(helper) ]", "[ ! -d \(sudoersPath) ]"
            ]
        }
        // Soketi kaldırmadan önce eski sahibini doğrula ve otomatik moda dön.
        // Yeni ikiliyi diske taşımak, bellekteki eski daemon'u değiştirmez.
        if afterInstallCommand == nil || !FanDaemon.isCurrentVersionRunning() || FanDaemon.legacyRunning() {
            steps.append("\"$tmpHelper\" --smc-fan stop")
        }
        // Soketini kaybetmiş v8 için yalnızca tam komut satırını eşleştir.
        steps += [
            "if /usr/bin/pgrep -u 0 -f -x \(legacy) >/dev/null; then " +
                "\"$tmpHelper\" --smc-fan auto; /usr/bin/pkill -u 0 -f -x \(legacy); " +
                "i=0; while /usr/bin/pgrep -u 0 -f -x \(legacy) >/dev/null; do i=$((i+1)); [ \"$i\" -le 30 ]; /bin/sleep 0.1; done; " +
                "\"$tmpHelper\" --smc-fan auto; else [ \"$?\" = 1 ]; fi",
            "if [ -S /tmp/supurgec-fan.sock ] && [ ! -L /tmp/supurgec-fan.sock ]; then /bin/rm -f /tmp/supurgec-fan.sock; fi"
        ]
        if let afterInstallCommand {
            steps += [
                "/bin/chmod 0755 \"$tmpHelper\"",
                "/bin/mv -fh \"$tmpHelper\" \(helper)", "tmpHelper=''",
                "/bin/mv -fh \"$tmpRule\" \(sudoersPath)", "tmpRule=''",
                afterInstallCommand
            ]
        } else {
            steps += [
                "/bin/rm -f \(helper)"
            ]
        }
        guard !Task.isCancelled else { return false }
        return (await runAsAdminAsync(steps.joined(separator: "; "))).ok
    }

    /// Betik sabit kalır. Kullanıcı metni ve yönetici komutları ayrı argv değerleridir.
    static func appleScriptAsync(_ source: String, arguments: [String] = []) async -> AppleScriptOutcome {
        guard !Task.isCancelled, !arguments.contains(where: { $0.contains("\0") }) else {
            return AppleScriptOutcome(stringValue: nil, errorMessage: "İşlem iptal edildi.", errorNumber: -128)
        }
        return await Task.detached(priority: .userInitiated) {
            let result = run("/usr/bin/osascript", ["-e", source, "--"] + arguments)
            var output = result.output
            if output.last == "\n" { output.removeLast() }
            guard result.status == 0 else {
                return AppleScriptOutcome(stringValue: nil, errorMessage: output,
                                          errorNumber: output.contains("(-128)") ? -128 : nil)
            }
            return AppleScriptOutcome(stringValue: output, errorMessage: nil, errorNumber: nil)
        }.value
    }
}
