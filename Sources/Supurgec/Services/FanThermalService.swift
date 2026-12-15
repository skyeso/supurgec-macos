import Foundation
import IOKit
import SwiftUI
import Darwin

// MARK: - AppleSMC Çekirdek Yapıları (80-Bayt Hizalı IOConnectCallStructMethod Protokolü)

private let KERNEL_INDEX_SMC: UInt32 = 2
private let SMC_CMD_READ_BYTES: UInt8 = 5
private let SMC_CMD_WRITE_BYTES: UInt8 = 6
private let SMC_CMD_READ_INDEX: UInt8 = 8
private let SMC_CMD_READ_KEYINFO: UInt8 = 9

private struct SMCKeyData_vers_t {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCKeyData_pLimitData_t {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyData_keyInfo_t {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var _pad0: UInt8 = 0
    var _pad1: UInt16 = 0
}

private typealias SMCBytes_t = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

private struct SMCKeyData_t {
    var key: UInt32 = 0
    var vers: SMCKeyData_vers_t = SMCKeyData_vers_t()
    var _padVers: UInt16 = 0
    var pLimitData: SMCKeyData_pLimitData_t = SMCKeyData_pLimitData_t()
    var keyInfo: SMCKeyData_keyInfo_t = SMCKeyData_keyInfo_t()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var _padData8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes_t = (
        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    )
}

// MARK: - Veri Modelleri

enum ThermalSensorCategory: String, CaseIterable, Identifiable, Sendable {
    case cpu = "İşlemci (CPU)"
    case gpu = "Grafik (GPU)"
    case memory = "Bellek & Anakart"
    case storage = "Depolama (SSD)"
    case battery = "Batarya & Güç"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .cpu: return "cpu.fill"
        case .gpu: return "sparkles.tv.fill"
        case .memory: return "memorychip.fill"
        case .storage: return "internaldrive.fill"
        case .battery: return "battery.100percent.bolt"
        }
    }

    var tint: Color {
        switch self {
        case .cpu: return Theme.iconSecondary
        case .gpu: return Theme.iconSecondary
        case .memory: return Theme.iconSecondary
        case .storage: return Theme.iconSecondary
        case .battery: return Theme.iconSecondary
        }
    }
}

struct ThermalSensorReading: Identifiable, Sendable {
    let id: String
    let name: String
    let rawKey: String
    let category: ThermalSensorCategory
    let celsius: Double

    var statusLabel: String {
        if celsius >= 90 { return "Çok Sıcak" }
        if celsius >= 75 { return "Yüksek" }
        if celsius >= 58 { return "Ilık" }
        return "Serin"
    }

    var statusColor: Color {
        if celsius >= 90 { return Theme.dangerRed }
        if celsius >= 75 { return Theme.warningAmber }
        if celsius >= 58 { return Theme.subtleText }
        return Theme.successGreen
    }
}

struct FanReading: Identifiable, Sendable {
    let id: Int
    let name: String
    let actualRPM: Double
    let minRPM: Double
    let maxRPM: Double
    let targetRPM: Double
    let isManualMode: Bool

    var loadRatio: Double {
        guard maxRPM > minRPM else { return 0 }
        if actualRPM <= 50 { return 0 }
        let clamped = min(max(actualRPM, minRPM), maxRPM)
        return (clamped - minRPM) / (maxRPM - minRPM)
    }

    var percentOfMax: Int {
        guard maxRPM > 0 else { return 0 }
        if actualRPM <= 50 { return 0 }
        return min(100, max(1, Int(((actualRPM / maxRPM) * 100).rounded())))
    }
}

enum FanControlPreset: String, CaseIterable, Identifiable {
    case auto = "auto"
    case silent = "silent"
    case balanced = "balanced"
    case turbo = "turbo"
    case custom = "custom"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Otomatik (macOS)"
        case .silent: return "Sessiz (Min Devir)"
        case .balanced: return "Dengeli (%50)"
        case .turbo: return "Tam Güç (Maks)"
        case .custom: return "Özel Hız (RPM)"
        }
    }

    var subtitle: String {
        switch self {
        case .auto: return "macOS termal eğrisi"
        case .silent: return "Sabit minimum devir"
        case .balanced: return "Orta seviye soğutma"
        case .turbo: return "Maksimum soğutma gücü"
        case .custom: return "Özel seçilen RPM hızı"
        }
    }

    var icon: String {
        switch self {
        case .auto: return "sparkles"
        case .silent: return "leaf.fill"
        case .balanced: return "wind"
        case .turbo: return "hurricane"
        case .custom: return "slider.horizontal.3"
        }
    }
}

// MARK: - Ortak Fan Profili Durum Yönetimi (Tek Doğruluk Kaynağı)

@MainActor
final class FanThermalService: ObservableObject {
    static let shared = FanThermalService()

    @Published private(set) var activeProfile: FanControlPreset = .auto
    @Published private(set) var isManualMode: Bool = false
    @Published private(set) var manualTargetRPMs: [Int: Double] = [:]

    private init() {}

    func selectProfile(_ profile: FanControlPreset, fans: [FanReading] = []) {
        activeProfile = profile
        isManualMode = (profile != .auto)
        switch profile {
        case .auto:
            manualTargetRPMs.removeAll()
        case .silent:
            for f in fans { manualTargetRPMs[f.id] = f.minRPM }
        case .balanced:
            for f in fans {
                manualTargetRPMs[f.id] = ((f.minRPM + (f.maxRPM - f.minRPM) * 0.50) / 50.0).rounded() * 50.0
            }
        case .turbo:
            for f in fans { manualTargetRPMs[f.id] = f.maxRPM }
        case .custom:
            break
        }
    }

    func selectCustomRPM(fanIndex: Int, rpm: Double, fans: [FanReading] = []) {
        let target = rpm.rounded()
        manualTargetRPMs[fanIndex] = target
        if let f = fans.first(where: { $0.id == fanIndex }) {
            let span = max(1, f.maxRPM - f.minRPM)
            let ratio = (target - f.minRPM) / span
            if ratio <= 0.03 { activeProfile = .silent }
            else if ratio >= 0.97 { activeProfile = .turbo }
            else if abs(ratio - 0.50) <= 0.04 { activeProfile = .balanced }
            else { activeProfile = .custom }
        } else {
            activeProfile = .custom
        }
        isManualMode = true
    }

    func effectiveTargetRPM(for fan: FanReading) -> Double {
        guard isManualMode else { return fan.targetRPM }
        if let manual = manualTargetRPMs[fan.id] {
            return min(max(manual, fan.minRPM), fan.maxRPM)
        }
        switch activeProfile {
        case .auto:
            return fan.targetRPM
        case .silent:
            return fan.minRPM
        case .balanced:
            return ((fan.minRPM + (fan.maxRPM - fan.minRPM) * 0.50) / 50.0).rounded() * 50.0
        case .turbo:
            return fan.maxRPM
        case .custom:
            return fan.targetRPM
        }
    }
}

// MARK: - Düşük Seviye SMC & IOHID Köprüsü

enum SMCBridge {
    static let helperPath = "/usr/local/libexec/supurgec-smc-helper"
    static let helperVersion = "v7"

    static func fourCC(_ str: String) -> UInt32 {
        var res: UInt32 = 0
        for b in str.utf8.prefix(4) {
            res = (res << 8) | UInt32(b)
        }
        return res
    }

    static func fourCCStr(_ val: UInt32) -> String {
        let b0 = UInt8((val >> 24) & 0xff)
        let b1 = UInt8((val >> 16) & 0xff)
        let b2 = UInt8((val >> 8) & 0xff)
        let b3 = UInt8(val & 0xff)
        return String(bytes: [b0, b1, b2, b3], encoding: .ascii) ?? "????"
    }

    fileprivate static func openConnection() -> io_connect_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else {
            return nil
        }
        return conn
    }

    fileprivate static func callSMC(_ conn: io_connect_t, _ input: inout SMCKeyData_t, _ output: inout SMCKeyData_t) -> kern_return_t {
        let inSize = MemoryLayout<SMCKeyData_t>.stride
        var outSize = MemoryLayout<SMCKeyData_t>.stride
        return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, &input, inSize, &output, &outSize)
    }

    fileprivate static func readKey(_ conn: io_connect_t, _ keyStr: String) -> (type: String, size: UInt32, attr: UInt8, bytes: [UInt8])? {
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = fourCC(keyStr)
        input.data8 = SMC_CMD_READ_KEYINFO
        guard callSMC(conn, &input, &output) == KERN_SUCCESS, output.result == 0 else {
            return nil
        }
        let size = output.keyInfo.dataSize
        let dtype = fourCCStr(output.keyInfo.dataType)
        let attr = output.keyInfo.dataAttributes

        var readIn = SMCKeyData_t()
        var readOut = SMCKeyData_t()
        readIn.key = fourCC(keyStr)
        readIn.keyInfo.dataSize = size
        readIn.data8 = SMC_CMD_READ_BYTES
        guard callSMC(conn, &readIn, &readOut) == KERN_SUCCESS, readOut.result == 0 else {
            return nil
        }
        let rawBytes = withUnsafeBytes(of: readOut.bytes) { Array($0.prefix(Int(size))) }
        return (dtype, size, attr, rawBytes)
    }

    fileprivate static func writeKey(_ conn: io_connect_t, _ keyStr: String, bytes: [UInt8]) -> Bool {
        var infoIn = SMCKeyData_t()
        var infoOut = SMCKeyData_t()
        infoIn.key = fourCC(keyStr)
        infoIn.data8 = SMC_CMD_READ_KEYINFO
        guard callSMC(conn, &infoIn, &infoOut) == KERN_SUCCESS, infoOut.result == 0 else {
            return false
        }

        var writeIn = SMCKeyData_t()
        var writeOut = SMCKeyData_t()
        writeIn.key = fourCC(keyStr)
        writeIn.data8 = SMC_CMD_WRITE_BYTES
        writeIn.keyInfo.dataSize = infoOut.keyInfo.dataSize

        withUnsafeMutableBytes(of: &writeIn.bytes) { buf in
            for i in 0..<min(bytes.count, buf.count) {
                buf[i] = bytes[i]
            }
        }
        let kr = callSMC(conn, &writeIn, &writeOut)
        return kr == KERN_SUCCESS && writeOut.result == 0
    }

    static func decodeValue(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "ui8 ":
            return bytes.first.map { Double($0) }
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let f = bytes.withUnsafeBytes { $0.load(as: Float.self) }
            return Double(f)
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        default:
            return nil
        }
    }

    static func encodeRPM(_ rpm: Double, type: String) -> [UInt8]? {
        switch type {
        case "flt ":
            var f = Float(rpm)
            return withUnsafeBytes(of: &f) { Array($0) }
        case "fpe2":
            let raw = UInt16(clamped: Int((rpm * 4.0).rounded()))
            return [UInt8((raw >> 8) & 0xff), UInt8(raw & 0xff)]
        case "ui16":
            let raw = UInt16(clamped: Int(rpm.rounded()))
            return [UInt8((raw >> 8) & 0xff), UInt8(raw & 0xff)]
        default:
            return nil
        }
    }

    /// Komut satırından (`--smc-fan ...`) root yetkisiyle çağrıldığında doğrudan SMC fan kontrolünü uygular.
    /// Başarılıysa `0`, başarısızsa `1` çıkış kodu döndürür.
    static func handleCLIArgumentsIfPresent(_ args: [String]) -> Int32? {
        // Kalıcı fan yardımcı daemon: root olarak çağrılır, SMC bağlantısını açık tutar
        // ve Unix soketinden komut dinler (süreç + sudo + kilit yenilemesi olmadan seri geçiş).
        if args.contains("--serve") {
            FanDaemon.serve()
            return 0
        }

        // Destek için salt-okunur donanım dökümü: uygulamayı açmadan sensör testi yapar.
        if args.contains("--smc-snapshot") {
            let snapshot = ThermalHardwareReader.sample()
            print(String(format: "CPU ortalama: %.1f °C (en sıcak: %.1f °C)", snapshot.cpuAverage, snapshot.cpuMax))
            print(String(format: "GPU ortalama: %.1f °C · SSD: %.1f °C · Batarya: %.1f °C", snapshot.gpuAverage, snapshot.ssdTemp, snapshot.batteryTemp))
            print("Fan sayısı: \(snapshot.fans.count)")
            for fan in snapshot.fans {
                let mode = fan.isManualMode ? "manuel" : "otomatik"
                print(String(format: "  Fan %d: %.0f RPM (min %.0f, maks %.0f, hedef %.0f) · %@",
                             fan.id, fan.actualRPM, fan.minRPM, fan.maxRPM, fan.targetRPM, mode))
            }
            print("Sensörler: \(snapshot.sensors.count)")
            for sensor in snapshot.sensors {
                print(String(format: "  %-6@ %-20@ %6.1f °C  %@",
                             sensor.rawKey as NSString,
                             sensor.category.rawValue as NSString,
                             sensor.celsius,
                             sensor.name as NSString))
            }
            if snapshot.fans.isEmpty == false, let conn = openConnection() {
                defer { IOServiceClose(conn) }
                print("Fan SMC anahtarları:")
                for key in ["F0Md", "F0Tg", "F0Mn", "F0Mx", "Ftst", "FS! "] {
                    if let info = readKey(conn, key),
                       let value = decodeValue(type: info.type, bytes: info.bytes) {
                        print(String(format: "  %@ tür=%@ boyut=%d nitelik=0x%02X değer=%.1f",
                                     key as NSString, info.type as NSString, info.size, info.attr, value))
                    } else {
                        print("  \(key): okunamadı")
                    }
                }
            }
            return 0
        }

        guard let idx = args.firstIndex(of: "--smc-fan"), idx + 1 < args.count else {
            return nil
        }

        let action = args[idx + 1]
        if action == "ping" {
            // Yardımcı ikilinin güncel sürümde ve root olarak çalışabildiğini doğrular.
            print(helperVersion)
            return 0
        }

        guard let conn = openConnection() else { return 2 }
        defer { IOServiceClose(conn) }

        let fanCount = Int(readKey(conn, "FNum").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0)
        guard fanCount > 0 else { return 3 }

        if action == "auto" {
            // Ftst (diagnostic unlock) varsa sıfırla, tüm fanları F%dMd = 0 (otomatik) yap ve FS! bayrağını sıfırla
            return setAutoMode(conn) ? 0 : 1
        } else if action == "unlock" {
            // Fanı otomatik moddan manuel moda (F%dMd = 1) geçir, hedef RPM'e dokunmadan.
            // Kilit açma ~3-6 sn sürer; panel açılırken arka planda çağrılarak kullanıcıya hissettirilmez.
            unlockFansIfNeeded(conn, fanIndices: Array(0..<fanCount))
            return 0
        } else if action == "set", idx + 3 < args.count,
                  let fanIndex = Int(args[idx + 2]),
                  let targetRPM = Double(args[idx + 3]),
                  fanIndex >= 0 && fanIndex < fanCount {
            return unlockAndSetFanRPM(conn, fanIndex: fanIndex, targetRPM: targetRPM) ? 0 : 5
        } else if action == "setall", idx + 2 < args.count,
                  let ratio = Double(args[idx + 2]) {
            let clampedRatio = min(max(ratio, 0.0), 1.0)
            var targets: [(Int, Double)] = []
            for i in 0..<fanCount {
                let minRPM = readKey(conn, "F\(i)Mn").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 1200
                let maxRPM = readKey(conn, "F\(i)Mx").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 6800
                let target = minRPM + (maxRPM - minRPM) * clampedRatio
                targets.append((i, target))
            }
            return unlockAndSetAllFans(conn, targets: targets) ? 0 : 5
        }
        return 1
    }

    /// Bazı Mac modellerinde `F0md` (küçük harf), bazılarında `F0Md` (büyük harf) kullanılır.
    fileprivate static func resolveFanModeKey(_ conn: io_connect_t, fanIndex: Int) -> String {
        let lower = "F\(fanIndex)md"
        if readKey(conn, lower) != nil { return lower }
        return "F\(fanIndex)Md"
    }

    /// Belirtilen SMC anahtarını `writeOut.result == 0` dönene kadar belirli aralıklarla yeniden dener.
    fileprivate static func writeKeyWithRetry(
        _ conn: io_connect_t,
        _ keyStr: String,
        bytes: [UInt8],
        maxAttempts: Int,
        delayUs: useconds_t
    ) -> Bool {
        for attempt in 0..<max(1, maxAttempts) {
            if writeKey(conn, keyStr, bytes: bytes) {
                return true
            }
            if attempt + 1 < maxAttempts {
                usleep(delayUs)
            }
        }
        return false
    }

    /// Stats.app (`eu.exelban.Stats.SMC.Helper` + `smc`) ile birebir aynı kilit açma ve hız yazma protokolü:
    /// 1) Fan zaten `F0Md == 1` (manuel modda) ise `F0Md` ve `Ftst`'e dokunmadan doğrudan `F0Tg` hedef devrini yazar (~1ms, anında geçiş!).
    /// 2) Fan `F0Md != 1` ise önce doğrudan `F0Md = 1` yazmayı dener.
    /// 3) Başarısız olursa (Apple Silicon `thermalmonitord` kilidi, `0x84`):
    ///    - `Ftst` anahtarını okur: zaten `1` ise 20 kez (100ms aralıkla) `F0Md = 1` yazmayı dener.
    ///    - `Ftst == 0` ise `Ftst = 1` yazar, `thermalmonitord`'un kilidi bırakması için bekler ve `F0Md = 1` yazmayı 300 keze kadar (100ms aralıkla) dener.
    /// 4) Son olarak hedef RPM değerini `F0Tg` anahtarına 10 denemeli (50ms aralıkla) yazar.
    fileprivate static func unlockAndSetFanRPM(_ conn: io_connect_t, fanIndex: Int, targetRPM: Double) -> Bool {
        let minRPM = readKey(conn, "F\(fanIndex)Mn").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 1200
        let maxRPM = readKey(conn, "F\(fanIndex)Mx").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 6800
        let safeRPM = min(max(targetRPM, minRPM), maxRPM)

        guard let tgInfo = readKey(conn, "F\(fanIndex)Tg"),
              let rpmBytes = encodeRPM(safeRPM, type: tgInfo.type) else {
            return false
        }

        return unlockAndSetAllFans(conn, targets: [(fanIndex, safeRPM)], preencoded: [fanIndex: rpmBytes])
    }

    /// Yalnızca kilit açma adımını çalıştırır (hedef RPM yazmaz). Fan zaten manuel moddaysa
    /// hiçbir şey yapmaz. Kalıcı daemon'un "unlock" komutu ve `unlockAndSetAllFans` tarafından kullanılır.
    fileprivate static func unlockFansIfNeeded(_ conn: io_connect_t, fanIndices: [Int]) {
        let fansNeedingUnlock = fanIndices.filter { i in
            let mdKey = resolveFanModeKey(conn, fanIndex: i)
            let currentMd = Int(readKey(conn, mdKey).flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0)
            return currentMd != 1
        }
        guard !fansNeedingUnlock.isEmpty else { return }

        // Önce doğrudan F%dMd = 1 yazmayı dene (kilitsiz Mac'lerde veya Ftst zaten devredeyse anında geçer)
        var remaining = fansNeedingUnlock.filter { i in
            let mdKey = resolveFanModeKey(conn, fanIndex: i)
            return !writeKey(conn, mdKey, bytes: [1])
        }
        guard !remaining.isEmpty else { return }

        // Doğrudan yazım reddedildi (thermalmonitord kilidi). Ftst anahtarını kontrol et:
        if let ftstInfo = readKey(conn, "Ftst") {
            let ftstVal = Int(decodeValue(type: ftstInfo.type, bytes: ftstInfo.bytes) ?? 0)
            if ftstVal != 1 {
                // Ftst == 0 ise Ftst = 1 yaz (100 deneme x 50ms)
                _ = writeKeyWithRetry(conn, "Ftst", bytes: [1], maxAttempts: 100, delayUs: 50_000)
            }
            // Ftst artık 1: F%dMd = 1 kabul edilene kadar bekle (thermalmonitord ~3-6 sn'de bırakır; 300 x 100ms'ye kadar)
            for _ in 0..<300 {
                usleep(100_000)
                remaining.removeAll { i in
                    let mdKey = resolveFanModeKey(conn, fanIndex: i)
                    return writeKey(conn, mdKey, bytes: [1])
                }
                if remaining.isEmpty { break }
            }
        } else {
            // Ftst anahtarı olmayan eski Intel modellerde FS! bitmask dene
            for i in remaining {
                if let fs = readKey(conn, "FS! "), fs.bytes.count >= 2 {
                    let currentMask = (UInt16(fs.bytes[0]) << 8) | UInt16(fs.bytes[1])
                    let newMask = currentMask | (1 << UInt16(i))
                    _ = writeKey(conn, "FS! ", bytes: [UInt8((newMask >> 8) & 0xff), UInt8(newMask & 0xff)])
                }
            }
        }
    }

    /// Tüm fanları otomatik moda döndürür (Ftst sıfırla, F%dMd = 0, FS! sıfırla).
    fileprivate static func setAutoMode(_ conn: io_connect_t) -> Bool {
        _ = writeKeyWithRetry(conn, "Ftst", bytes: [0], maxAttempts: 10, delayUs: 50_000)
        let fanCount = Int(readKey(conn, "FNum").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0)
        for i in 0..<max(1, fanCount) {
            let mdKey = resolveFanModeKey(conn, fanIndex: i)
            _ = writeKeyWithRetry(conn, mdKey, bytes: [0], maxAttempts: 10, delayUs: 50_000)
        }
        if let fs = readKey(conn, "FS! ") {
            _ = writeKey(conn, "FS! ", bytes: Array(repeating: 0, count: Int(fs.size)))
        }
        return true
    }

    fileprivate static func unlockAndSetAllFans(
        _ conn: io_connect_t,
        targets: [(Int, Double)],
        preencoded: [Int: [UInt8]] = [:]
    ) -> Bool {
        var encodedMap = preencoded
        for (i, rpm) in targets where encodedMap[i] == nil {
            let minRPM = readKey(conn, "F\(i)Mn").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 1200
            let maxRPM = readKey(conn, "F\(i)Mx").flatMap { decodeValue(type: $0.type, bytes: $0.bytes) } ?? 6800
            let safeRPM = min(max(rpm, minRPM), maxRPM)
            guard let tgInfo = readKey(conn, "F\(i)Tg"),
                  let bytes = encodeRPM(safeRPM, type: tgInfo.type) else {
                return false
            }
            encodedMap[i] = bytes
        }

        // Adım 1: Manuel modda olmayan fanları manuel moda (F%dMd = 1) geçir
        unlockFansIfNeeded(conn, fanIndices: targets.map(\.0))

        // Adım 2: Tüm fanlar için hedef RPM (F%dTg) değerini 10 denemeli (50ms aralıkla) yaz
        var allTargetsWritten = true
        for (i, _) in targets {
            guard let rpmBytes = encodedMap[i] else { continue }
            if !writeKeyWithRetry(conn, "F\(i)Tg", bytes: rpmBytes, maxAttempts: 10, delayUs: 50_000) {
                allTargetsWritten = false
            }
        }
        return allTargetsWritten
    }
}

// MARK: - Kalıcı Fan Yardımcı Daemon (Unix Soket, Stats.app Benzeri)

private func fanDaemonMakeSockaddr(_ path: String) -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
        let buf = rawBuf.bindMemory(to: CChar.self)
        for (i, b) in bytes.enumerated() where i < buf.count - 1 {
            buf[i] = CChar(b)
        }
        buf[min(bytes.count, buf.count - 1)] = 0
    }
    return addr
}

enum FanDaemon {
    static let socketPath = "/tmp/supurgec-fan.sock"

    // MARK: Sunucu (root olarak `--serve` ile çalışır)

    static func serve() {
        signal(SIGPIPE, SIG_IGN)
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { exit(1) }
        let addr = fanDaemonMakeSockaddr(socketPath)
        let bindResult = withUnsafePointer(to: addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else { exit(1) }
        guard listen(fd, 8) == 0 else { exit(1) }

        // SMC bağlantısını BİR KEZ aç ve açık tut.
        let conn = SMCBridge.openConnection()

        while true {
            var clientAddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let cfd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    accept(fd, sa, &len)
                }
            }
            guard cfd >= 0 else { continue }

            let handle = FileHandle(fileDescriptor: cfd, closeOnDealloc: true)
            var buf = Data()
            while true {
                let chunk = handle.readData(ofLength: 4096)
                if chunk.isEmpty { break }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let lineData = buf.subdata(in: buf.startIndex..<nl)
                    buf.removeSubrange(buf.startIndex...nl)
                    let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    if line.isEmpty { continue }
                    let reply = handleCommand(line, conn: conn)
                    handle.write((reply + "\n").data(using: .utf8)!)
                }
            }
            try? handle.close()
        }
    }

    private static func handleCommand(_ line: String, conn: io_connect_t?) -> String {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let op = parts.first else { return "ERR" }

        switch op {
        case "ping":
            return "PONG \(SMCBridge.helperVersion)"

        case "auto":
            guard let c = conn else { return "ERR nosmc" }
            return SMCBridge.setAutoMode(c) ? "OK" : "ERR"

        case "unlock":
            guard let c = conn else { return "ERR nosmc" }
            let fanCount = Int(SMCBridge.readKey(c, "FNum").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0)
            guard fanCount > 0 else { return "ERR" }
            SMCBridge.unlockFansIfNeeded(c, fanIndices: Array(0..<fanCount))
            return "OK"

        case "set":
            guard parts.count >= 3, let fan = Int(parts[1]), let rpm = Double(parts[2]), let c = conn else {
                return "ERR"
            }
            return SMCBridge.unlockAndSetFanRPM(c, fanIndex: fan, targetRPM: rpm) ? "OK" : "ERR"

        case "setall":
            guard parts.count >= 2, let ratio = Double(parts[1]), let c = conn else { return "ERR" }
            let fanCount = Int(SMCBridge.readKey(c, "FNum").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0)
            guard fanCount > 0 else { return "ERR" }
            let clamped = min(max(ratio, 0.0), 1.0)
            var targets: [(Int, Double)] = []
            for i in 0..<fanCount {
                let minRPM = SMCBridge.readKey(c, "F\(i)Mn").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 1200
                let maxRPM = SMCBridge.readKey(c, "F\(i)Mx").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 6800
                targets.append((i, minRPM + (maxRPM - minRPM) * clamped))
            }
            return SMCBridge.unlockAndSetAllFans(c, targets: targets) ? "OK" : "ERR"

        default:
            return "ERR"
        }
    }

    // MARK: İstemci (uygulama içinden çağrılır)

    /// Mevcut uygulama komutlarını (`["set", fan, rpm]` gibi) daemon komut dizisine çevirir.
    static func commandString(_ args: [String]) -> String? {
        guard let first = args.first else { return nil }
        switch first {
        case "auto":
            return "auto"
        case "setall":
            guard args.count >= 2 else { return nil }
            return "setall \(args[1])"
        case "set":
            guard args.count >= 3 else { return nil }
            return "set \(args[1]) \(args[2])"
        default:
            return nil
        }
    }

    @discardableResult
    static func send(_ command: String) -> (reply: String, ok: Bool) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return ("", false) }
        let addr = fanDaemonMakeSockaddr(socketPath)
        let cr = withUnsafePointer(to: addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard cr == 0 else {
            close(fd)
            return ("", false)
        }
        let payload = (command + "\n").data(using: .utf8)!
        payload.withUnsafeBytes { raw in
            _ = Darwin.write(fd, raw.baseAddress!, raw.count)
        }
        shutdown(fd, SHUT_WR)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let data = handle.readDataToEndOfFile()
        let reply = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (reply, true)
    }

    /// Daemon zaten koşuyorsa komutu gönderir (daemon başlatmaz).
    static func trySend(_ args: [String]) -> Int32? {
        guard let cmd = commandString(args) else { return nil }
        let (reply, ok) = send(cmd)
        guard ok else { return nil }
        return reply.hasPrefix("OK") ? 0 : 5
    }

    /// Daemon koşmuyorsa `sudo -n helper --serve` ile arka planda başlatır.
    @discardableResult
    static func ensureRunning() -> Bool {
        if send("ping").ok { return true }
        let helper = SMCBridge.helperPath
        guard FileManager.default.isExecutableFile(atPath: helper) else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", helper, "--serve"]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        for _ in 0..<30 {
            usleep(50_000)
            if send("ping").ok { return true }
        }
        return false
    }

    /// Daemon'ı hazırlayıp komutu gönderir; daemon kullanılamıyorsa nil döner (eski yola düşülür).
    static func run(_ args: [String]) -> Int32? {
        guard let cmd = commandString(args) else { return nil }
        guard ensureRunning() else { return nil }
        let (reply, ok) = send(cmd)
        guard ok else { return nil }
        return reply.hasPrefix("OK") ? 0 : 5
    }
}

private extension UInt16 {
    init(clamped value: Int) {
        if value < 0 { self = 0 }
        else if value > Int(UInt16.max) { self = UInt16.max }
        else { self = UInt16(value) }
    }
}

// MARK: - Canlı Fan ve Termal Sensör Okuyucu

enum ThermalHardwareReader {
    private typealias IOHIDEventSystemClientCreateFunc = @convention(c) (CFAllocator?) -> CFTypeRef?
    private typealias IOHIDEventSystemClientSetMatchingFunc = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias IOHIDEventSystemClientCopyServicesFunc = @convention(c) (CFTypeRef) -> CFArray?
    private typealias IOHIDServiceClientCopyPropertyFunc = @convention(c) (CFTypeRef, CFString) -> CFTypeRef?
    private typealias IOHIDServiceClientCopyEventFunc = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> CFTypeRef?
    private typealias IOHIDEventGetFloatValueFunc = @convention(c) (CFTypeRef, Int32) -> Double

    struct Snapshot: Sendable {
        let cpuAverage: Double
        let cpuMax: Double
        let gpuAverage: Double
        let ssdTemp: Double
        let batteryTemp: Double
        let sensors: [ThermalSensorReading]
        let fans: [FanReading]
    }

    // Bilinen Apple Silicon & Intel SMC sıcaklık anahtarları
    private static let smcSensorCandidates: [(key: String, name: String, category: ThermalSensorCategory)] = [
        // CPU Performans & Verimlilik Çekirdekleri (M1/M2/M3/M4 + Intel)
        ("Tp01", "CPU Performans Çekirdeği 1", .cpu),
        ("Tp05", "CPU Performans Çekirdeği 2", .cpu),
        ("Tp09", "CPU Performans Çekirdeği 3", .cpu),
        ("Tp0D", "CPU Performans Çekirdeği 4", .cpu),
        ("Tp0V", "CPU Performans Çekirdeği 5", .cpu),
        ("Tp0Y", "CPU Performans Çekirdeği 6", .cpu),
        ("Tp0b", "CPU Performans Çekirdeği 7", .cpu),
        ("Tp0e", "CPU Performans Çekirdeği 8", .cpu),
        ("Tp1B", "CPU Küme Sensörü A", .cpu),
        ("Tp1F", "CPU Küme Sensörü B", .cpu),
        ("Tp1R", "CPU Küme Sensörü C", .cpu),
        ("Te05", "CPU Verimlilik Çekirdeği 1", .cpu),
        ("Te09", "CPU Verimlilik Çekirdeği 2", .cpu),
        ("Te0H", "CPU Verimlilik Çekirdeği 3", .cpu),
        ("Te0S", "CPU Verimlilik Çekirdeği 4", .cpu),
        ("TC0P", "CPU Yakınlık Sensörü", .cpu),
        ("TC0E", "CPU Çekirdek Paketi", .cpu),
        ("TC0D", "CPU Die Sensörü", .cpu),

        // GPU Çekirdekleri
        ("Tg0D", "GPU Grafik Kümesi 1", .gpu),
        ("Tg0H", "GPU Grafik Kümesi 2", .gpu),
        ("Tg0L", "GPU Grafik Kümesi 3", .gpu),
        ("Tg0P", "GPU Grafik Kümesi 4", .gpu),
        ("Tg0V", "GPU Grafik Kümesi 5", .gpu),
        ("Tg0Y", "GPU Grafik Kümesi 6", .gpu),
        ("Tg0e", "GPU Grafik Kümesi 7", .gpu),
        ("Tg0k", "GPU Grafik Kümesi 8", .gpu),
        ("Tg0n", "GPU Grafik Kümesi 9", .gpu),
        ("TG0P", "GPU Yakınlık", .gpu),
        ("TG0D", "GPU Die", .gpu),

        // Bellek, SoC, Anakart & Wi-Fi
        ("TCMb", "SoC / Bellek Kontrolcüsü", .memory),
        ("TVD0", "SoC Güç Regülatörü (VRM)", .memory),
        ("TVmS", "Birleşik Bellek (RAM) Modülü", .memory),
        ("TPDX", "Anakart Güç Dağıtımı", .memory),
        ("TW0P", "Kablosuz Ağ (Wi-Fi) Modülü", .memory),
        ("Ts0M", "Kasa / Avuç İçi Sensörü", .memory),

        // SSD / NAND Depolama
        ("TH0A", "NVMe SSD Kontrolcü A", .storage),
        ("TH0B", "NVMe SSD Kontrolcü B", .storage),
        ("TH0x", "NAND Flash Depolama", .storage),

        // Batarya
        ("TB0T", "Batarya Ana Sensörü", .battery),
        ("TB1T", "Batarya Hücre Grubu 1", .battery),
        ("TB2T", "Batarya Hücre Grubu 2", .battery)
    ]

    static func sample() -> Snapshot {
        var sensors: [ThermalSensorReading] = []
        var fans: [FanReading] = []

        if let conn = SMCBridge.openConnection() {
            defer { IOServiceClose(conn) }

            // 1. Fan okumaları
            let fanCount = Int(SMCBridge.readKey(conn, "FNum").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0)
            let fsMask: UInt16 = {
                if let fs = SMCBridge.readKey(conn, "FS! "), fs.bytes.count >= 2 {
                    return (UInt16(fs.bytes[0]) << 8) | UInt16(fs.bytes[1])
                }
                return 0
            }()

            for i in 0..<fanCount {
                let ac = SMCBridge.readKey(conn, "F\(i)Ac").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0
                let mn = SMCBridge.readKey(conn, "F\(i)Mn").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 1200
                let mx = SMCBridge.readKey(conn, "F\(i)Mx").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 6500
                let tg = SMCBridge.readKey(conn, "F\(i)Tg").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? ac
                let md = Int(SMCBridge.readKey(conn, "F\(i)Md").flatMap { SMCBridge.decodeValue(type: $0.type, bytes: $0.bytes) } ?? 0)

                // Apple Silicon'da F0Md=1 manuel moddur (0 veya 3 otomatik sistem modudur)
                let isManual = (md == 1) || ((fsMask & (1 << UInt16(i))) != 0)
                let label: String
                if fanCount == 1 {
                    label = "Ana Soğutma Fanı"
                } else if i == 0 {
                    label = "Sol Fan (Fan 1)"
                } else if i == 1 {
                    label = "Sağ Fan (Fan 2)"
                } else {
                    label = "Fan \(i + 1)"
                }

                fans.append(FanReading(
                    id: i,
                    name: label,
                    actualRPM: max(0, ac),
                    minRPM: max(500, mn),
                    maxRPM: max(mn + 500, mx),
                    targetRPM: max(0, tg),
                    isManualMode: isManual
                ))
            }

            // 2. SMC Sıcaklık sensörleri
            for item in smcSensorCandidates {
                if let r = SMCBridge.readKey(conn, item.key),
                   let val = SMCBridge.decodeValue(type: r.type, bytes: r.bytes),
                   val >= 16.0 && val <= 118.0 {
                    sensors.append(ThermalSensorReading(
                        id: "smc.\(item.key)",
                        name: item.name,
                        rawKey: item.key,
                        category: item.category,
                        celsius: val
                    ))
                }
            }
        }

        // 3. IOHIDEventSystem PMU sensörleri (SMC adayları yetersizse veya ek NAND/PMU okumaları için)
        let hidSensors = sampleIOHIDSensors(existingCount: sensors.count)
        for h in hidSensors {
            if !sensors.contains(where: { $0.id == h.id }) {
                sensors.append(h)
            }
        }

        let cpuReadings = sensors.filter { $0.category == .cpu }.map(\.celsius)
        let gpuReadings = sensors.filter { $0.category == .gpu }.map(\.celsius)
        let ssdReadings = sensors.filter { $0.category == .storage }.map(\.celsius)
        let batReadings = sensors.filter { $0.category == .battery }.map(\.celsius)

        let cpuAvg = cpuReadings.isEmpty ? 42.0 : (cpuReadings.reduce(0, +) / Double(cpuReadings.count))
        let cpuMax = cpuReadings.max() ?? cpuAvg
        let gpuAvg = gpuReadings.isEmpty ? (cpuAvg * 0.94) : (gpuReadings.reduce(0, +) / Double(gpuReadings.count))
        let ssdAvg = ssdReadings.isEmpty ? 32.0 : (ssdReadings.reduce(0, +) / Double(ssdReadings.count))
        let batAvg = batReadings.isEmpty ? 28.0 : (batReadings.reduce(0, +) / Double(batReadings.count))

        return Snapshot(
            cpuAverage: cpuAvg,
            cpuMax: cpuMax,
            gpuAverage: gpuAvg,
            ssdTemp: ssdAvg,
            batteryTemp: batAvg,
            sensors: sensors,
            fans: fans
        )
    }

    private static func sampleIOHIDSensors(existingCount: Int) -> [ThermalSensorReading] {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let copyServSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let copyPropSym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let copyEventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let getFloatSym = dlsym(handle, "IOHIDEventGetFloatValue") else {
            return []
        }

        let create = unsafeBitCast(createSym, to: IOHIDEventSystemClientCreateFunc.self)
        let setMatch = unsafeBitCast(matchSym, to: IOHIDEventSystemClientSetMatchingFunc.self)
        let copyServices = unsafeBitCast(copyServSym, to: IOHIDEventSystemClientCopyServicesFunc.self)
        let copyProp = unsafeBitCast(copyPropSym, to: IOHIDServiceClientCopyPropertyFunc.self)
        let copyEvent = unsafeBitCast(copyEventSym, to: IOHIDServiceClientCopyEventFunc.self)
        let getFloat = unsafeBitCast(getFloatSym, to: IOHIDEventGetFloatValueFunc.self)

        guard let client = create(kCFAllocatorDefault) else { return [] }
        let match: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        setMatch(client, match as CFDictionary)
        guard let services = copyServices(client) as? [AnyObject] else { return [] }

        var results: [ThermalSensorReading] = []
        var seenProducts = Set<String>()

        for s in services {
            guard let rawName = copyProp(s, "Product" as CFString) as? String,
                  !rawName.isEmpty,
                  !rawName.contains("tcal"),
                  !seenProducts.contains(rawName),
                  let ev = copyEvent(s, 15, 0, 0) else { continue }
            let val = getFloat(ev, 15 << 16)
            guard val >= 16.0 && val <= 118.0 else { continue }
            seenProducts.insert(rawName)

            if rawName.lowercased().contains("nand") {
                results.append(ThermalSensorReading(
                    id: "hid.\(rawName)",
                    name: "Apple NAND SSD Çipi",
                    rawKey: "NAND",
                    category: .storage,
                    celsius: val
                ))
            } else if existingCount < 4 {
                if rawName.hasPrefix("PMU tdie") {
                    let num = rawName.replacingOccurrences(of: "PMU tdie", with: "")
                    results.append(ThermalSensorReading(
                        id: "hid.\(rawName)",
                        name: "SoC Çekirdek Die \(num)",
                        rawKey: "tdie\(num)",
                        category: .cpu,
                        celsius: val
                    ))
                } else if rawName.hasPrefix("PMU tdev") {
                    let num = rawName.replacingOccurrences(of: "PMU tdev", with: "")
                    results.append(ThermalSensorReading(
                        id: "hid.\(rawName)",
                        name: "Grafik / SoC Kümesi \(num)",
                        rawKey: "tdev\(num)",
                        category: .gpu,
                        celsius: val
                    ))
                } else if rawName.contains("battery") {
                    results.append(ThermalSensorReading(
                        id: "hid.battery",
                        name: "Batarya Sensörü",
                        rawKey: "BAT",
                        category: .battery,
                        celsius: val
                    ))
                }
            }
        }
        return results
    }
}
