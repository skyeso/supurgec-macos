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

    // Hızlanmakta olan fanın anlık devrini değil, SMC hedefini karşılaştır.
    static func matches(_ actual: Double, _ requested: Double) -> Bool {
        actual.isFinite && requested.isFinite && abs(actual - requested) <= 2
    }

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

extension FanControlPreset {
    static func observed(in fans: [FanReading], locked: Bool?) -> Self? {
        if locked == false { return .auto }
        guard locked == true, !fans.isEmpty else { return nil }
        guard fans.allSatisfy(\.isManualMode) else { return .custom }
        if fans.allSatisfy({ FanReading.matches($0.targetRPM, $0.minRPM) }) { return .silent }
        if fans.allSatisfy({ FanReading.matches($0.targetRPM, $0.maxRPM) }) { return .turbo }
        if fans.allSatisfy({ FanReading.matches($0.targetRPM, ($0.minRPM + $0.maxRPM) / 2) }) { return .balanced }
        return .custom
    }
}

/// Sensör kaybında ve kritik sıcaklıkta manuel denetimi durdur. Eşik çevresinde gidip gelmeyi önle.
struct FanThermalGuard {
    private(set) var blocked = true
    private var overheated = false

    mutating func update(peak: Double?) {
        guard let peak, peak.isFinite else { blocked = true; return }
        if peak >= 98 { overheated = true }
        if peak < 95 { overheated = false }
        blocked = overheated
    }
}

// MARK: - Düşük Seviye SMC & IOHID Köprüsü

enum FanCommandResult: String, Sendable {
    case ok = "OK"
    case noSMC = "ERR nosmc"
    case noFans = "ERR fans"
    case invalid = "ERR command"
    case limits = "ERR limits"
    case mode = "ERR mode"
    case write = "ERR write"
    case readback = "ERR readback"
    case restore = "ERR restore"
    case thermal = "ERR thermal"
    case peer = "ERR peer"
    case transport = "ERR transport"
    case incompatible = "ERR protocol"
    case setup = "ERR setup"
    case start = "ERR start"
}

enum SMCBridge {
    static let helperPath = "/Library/PrivilegedHelperTools/com.eso.supurgec.smc"
    static let helperVersion = "v9"
    // İlk v9 ikilisi de "PONG v9" döndürüyordu. Eski doğrulama mantığını yeniden kullanma.
    static let helperBuild = helperVersion + ".1"
    static let pong = "PONG " + helperBuild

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

    fileprivate static func readKey(_ conn: io_connect_t, _ keyStr: String, missing: (() -> Void)? = nil) -> (type: String, size: UInt32, attr: UInt8, bytes: [UInt8])? {
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = fourCC(keyStr)
        input.data8 = SMC_CMD_READ_KEYINFO
        guard callSMC(conn, &input, &output) == KERN_SUCCESS else { return nil }
        guard output.result == 0 else {
            if output.result == 0x84 { missing?() } // kSMCKeyNotFound
            return nil
        }
        let size = output.keyInfo.dataSize
        guard (1...32).contains(size) else { return nil }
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
        guard (1...32).contains(bytes.count),
              callSMC(conn, &infoIn, &infoOut) == KERN_SUCCESS, infoOut.result == 0,
              infoOut.keyInfo.dataSize == UInt32(bytes.count) else {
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
            let f = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            return f.isFinite ? Double(f) : nil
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
        guard rpm.isFinite, (0...Double(UInt16.max)).contains(rpm) else { return nil }
        switch type {
        case "flt ":
            var f = Float(rpm)
            return withUnsafeBytes(of: &f) { Array($0) }
        case "fpe2":
            guard let raw = UInt16(exactly: (rpm * 4).rounded()) else { return nil }
            return [UInt8((raw >> 8) & 0xff), UInt8(raw & 0xff)]
        case "ui16":
            guard let raw = UInt16(exactly: rpm.rounded()) else { return nil }
            return [UInt8((raw >> 8) & 0xff), UInt8(raw & 0xff)]
        default:
            return nil
        }
    }

    static func handleCLIArgumentsIfPresent(_ args: [String]) -> Int32? {
        let command = Array(args.dropFirst())
        if geteuid() == 0 {
            if command == Shell.FanInvocation.serve.arguments { return FanDaemon.serve() }
            if command == ["--smc-fan", "stop"] { return FanDaemon.stopForRemoval() ? 0 : 1 }
            guard command == Shell.FanInvocation.ping.arguments || command == Shell.FanInvocation.auto.arguments else { return 64 }
            guard let conn = openConnection() else { return 2 }
            defer { IOServiceClose(conn) }
            guard let count = fanCount(conn) else { return 2 }
            if command.last == "ping" {
                print(helperBuild)
                return 0
            }
            return count == 0 || setAutoMode(conn) ? 0 : 1
        }

        if command == ["--smc-snapshot"] {
            let snapshot = ThermalHardwareReader.sample()
            let cpuAvgTxt = snapshot.cpuAverage.map { String(format: "%.1f °C", $0) } ?? "—"
            let cpuMaxTxt = snapshot.cpuMax.map { String(format: "%.1f °C", $0) } ?? "—"
            let gpuAvgTxt = snapshot.gpuAverage.map { String(format: "%.1f °C", $0) } ?? "—"
            let ssdTxt = snapshot.ssdTemp.map { String(format: "%.1f °C", $0) } ?? "—"
            let batTxt = snapshot.batteryTemp.map { String(format: "%.1f °C", $0) } ?? "—"
            print("CPU ortalama: \(cpuAvgTxt) (en sıcak: \(cpuMaxTxt))")
            print("GPU ortalama: \(gpuAvgTxt) · SSD: \(ssdTxt) · Batarya: \(batTxt)")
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

        return command.contains("--serve") || command.contains("--smc-fan") ? 64 : nil
    }

    fileprivate static func value(_ conn: io_connect_t, _ key: String) -> Double? {
        readKey(conn, key).flatMap { decodeValue(type: $0.type, bytes: $0.bytes) }
    }

    fileprivate static func fanCount(_ conn: io_connect_t) -> Int? {
        // F0..F9, tek basamaklı indeks dört baytlık anahtara sığmalı.
        guard let raw = value(conn, "FNum"), let count = Int(exactly: raw),
              (0...10).contains(count) else { return nil }
        return count
    }

    fileprivate static func limits(_ conn: io_connect_t, _ index: Int) -> ClosedRange<Double>? {
        guard let low = value(conn, "F\(index)Mn"), let high = value(conn, "F\(index)Mx"),
              low.isFinite, high.isFinite, low >= 0, low < high, high <= Double(UInt16.max) else { return nil }
        return low...high
    }

    /// Desteklenmeyen anahtar ile geçici okuma hatasını ayır. Hatalı okumayı "otomatik" sayma.
    fileprivate struct Controls {
        var diagnostic: UInt8?
        var mask: UInt16?
        var modes: [Int: (key: String, value: UInt8)] = [:]
        var complete = true

        func manual(_ index: Int) -> Bool? {
            if modes[index]?.value == 1 || ((mask ?? 0) & (1 << index)) != 0 { return true }
            guard complete, modes[index] != nil || mask != nil else { return nil }
            return false
        }

        var locked: Bool? {
            if (diagnostic ?? 0) != 0 || (mask ?? 0) != 0 || modes.values.contains(where: { $0.value == 1 }) {
                return true
            }
            return complete ? false : nil
        }
    }

    fileprivate static func controls(_ conn: io_connect_t, count: Int) -> Controls {
        var state = Controls()
        guard count > 0 else { return state }
        var absent = false
        if let diagnostic = readKey(conn, "Ftst", missing: { absent = true }), diagnostic.size == 1 {
            state.diagnostic = diagnostic.bytes.first
        } else if !absent {
            state.complete = false
        }

        // Bir takma adın okunamaması diğerinin geçerli değerini geçersiz kılmaz.
        var unreadableMode = false
        for i in 0..<count {
            var failed = false
            for key in ["F\(i)Md", "F\(i)md"] {
                var missing = false
                guard let raw = readKey(conn, key, missing: { missing = true }), raw.size == 1,
                      let mode = raw.bytes.first else {
                    if !missing { failed = true }
                    continue
                }
                state.modes[i] = (key, mode)
                if ![0, 1, 3].contains(mode) { state.complete = false }
                break
            }
            if state.modes[i] == nil && failed { unreadableMode = true }
        }
        #if arch(arm64)
        // Apple Silicon'da fan başına mod varken Intel maskesi yetkili kaynak değildir.
        if state.modes.count == count { return state }
        #endif
        absent = false
        if let fs = readKey(conn, "FS! ", missing: { absent = true }), fs.size == 2 {
            state.mask = UInt16(fs.bytes[0]) << 8 | UInt16(fs.bytes[1])
        } else if !absent || state.modes.count != count {
            state.complete = false
        }
        if unreadableMode { state.complete = false }
        return state
    }

    static func manualLock() -> Bool? {
        guard let conn = openConnection() else { return nil }
        defer { IOServiceClose(conn) }
        guard let count = fanCount(conn) else { return nil }
        return controls(conn, count: count).locked
    }

    /// Belirtilen SMC anahtarını `writeOut.result == 0` dönene kadar belirli aralıklarla yeniden dener.
    fileprivate static func writeKeyWithRetry(
        _ conn: io_connect_t,
        _ keyStr: String,
        bytes: [UInt8],
        maxAttempts: Int,
        delayUs: useconds_t,
        allowed: () -> Bool = { true }
    ) -> Bool {
        for attempt in 0..<max(1, maxAttempts) {
            guard allowed() else { return false }
            if writeKey(conn, keyStr, bytes: bytes) {
                return true
            }
            if attempt + 1 < maxAttempts {
                usleep(delayUs)
            }
        }
        return false
    }

    // Başarılı yazımdan sonra SMC birkaç örnek boyunca eski değeri döndürebilir.
    private static func waitForReadback(allowed: () -> Bool = { true }, _ verified: () -> Bool) -> Bool {
        for _ in 0..<6 {
            usleep(40_000)
            guard allowed() else { return false }
            if verified() { return true }
        }
        return false
    }

    fileprivate static func setAutoMode(_ conn: io_connect_t) -> Bool {
        guard let count = fanCount(conn) else { return false }
        let before = controls(conn, count: count)
        var success = true
        // Bir anahtar reddedilse de diğer fanların kilidini bırakmayı dene.
        func clear(_ key: String, size: Int = 1) {
            if !writeKeyWithRetry(conn, key, bytes: Array(repeating: 0, count: size),
                                  maxAttempts: 10, delayUs: 50_000) { success = false }
        }
        // Önce fanları bırak. Ftst kapandığında sistem mod yazımını kilitleyebilir.
        for mode in before.modes.values where mode.value != 0 && mode.value != 3 { clear(mode.key) }
        if let mask = before.mask, mask != 0 { clear("FS! ", size: 2) }
        if let diagnostic = before.diagnostic, diagnostic != 0 { clear("Ftst") }

        return success && waitForReadback {
            let after = controls(conn, count: count)
            guard after.locked == false, fanCount(conn) == count,
                  before.diagnostic == nil || after.diagnostic == 0,
                  before.mask == nil || after.mask == 0 else { return false }
            return before.modes.allSatisfy { after.modes[$0.key]?.key == $0.value.key }
        }
    }

    private static func unlockFansIfNeeded(
        _ conn: io_connect_t, fanIndices: [Int], allowed: () -> Bool
    ) -> Bool {
        guard let count = fanCount(conn), !fanIndices.isEmpty,
              fanIndices.allSatisfy({ (0..<count).contains($0) }) else { return false }
        let current = controls(conn, count: count)
        guard current.complete else { return false }
        var remaining: [Int] = []
        for i in fanIndices where current.manual(i) != true {
            guard allowed() else { return false }
            if let mode = current.modes[i], writeKey(conn, mode.key, bytes: [1]),
               waitForReadback(allowed: allowed, { readKey(conn, mode.key)?.bytes == [1] }) { continue }
            remaining.append(i)
        }
        if !remaining.isEmpty {
            if let diagnostic = current.diagnostic {
                guard remaining.allSatisfy({ current.modes[$0] != nil }) else { return false }
                if diagnostic != 1 {
                    guard writeKeyWithRetry(conn, "Ftst", bytes: [1], maxAttempts: 100, delayUs: 50_000, allowed: allowed),
                          waitForReadback(allowed: allowed, { readKey(conn, "Ftst")?.bytes == [1] }) else { return false }
                }
                // thermalmonitord kilidi bırakırken her denemede iptal ve sıcaklığı denetle.
                let deadline = ProcessInfo.processInfo.systemUptime + 30
                while ProcessInfo.processInfo.systemUptime < deadline {
                    usleep(100_000)
                    guard allowed() else { return false }
                    remaining.removeAll { i in
                        guard let mode = current.modes[i] else { return false }
                        guard allowed(), writeKey(conn, mode.key, bytes: [1]) else { return false }
                        return waitForReadback(allowed: allowed) { readKey(conn, mode.key)?.bytes == [1] }
                    }
                    if remaining.isEmpty { break }
                }
                guard remaining.isEmpty else { return false }
            } else if var mask = current.mask {
                for i in remaining { mask |= 1 << i }
                guard allowed(), writeKey(conn, "FS! ", bytes: [UInt8(mask >> 8), UInt8(mask & 255)]) else { return false }
            } else { return false }
        }
        return waitForReadback(allowed: allowed) {
            let after = controls(conn, count: count)
            return after.complete && fanIndices.allSatisfy { after.manual($0) == true }
        }
    }

    fileprivate static func setTargets(
        _ conn: io_connect_t, targets: [(Int, Double)], allowed: () -> Bool
    ) -> FanCommandResult {
        guard let count = fanCount(conn), !targets.isEmpty else { return .noFans }
        var encoded: [Int: [UInt8]] = [:]
        for (i, rpm) in targets {
            guard (0..<count).contains(i), encoded[i] == nil, rpm.isFinite,
                  let range = limits(conn, i), range.contains(rpm) else { return .limits }
            guard let key = readKey(conn, "F\(i)Tg"), let bytes = encodeRPM(rpm, type: key.type),
                  key.size == bytes.count, let actual = decodeValue(type: key.type, bytes: bytes),
                  range.contains(actual) else { return .write }
            encoded[i] = bytes
        }
        guard allowed(), unlockFansIfNeeded(conn, fanIndices: targets.map(\.0), allowed: allowed) else { return .mode }
        for (i, _) in targets {
            guard let bytes = encoded[i],
                  writeKeyWithRetry(conn, "F\(i)Tg", bytes: bytes, maxAttempts: 10, delayUs: 50_000, allowed: allowed)
            else { return .write }
        }
        let verified = waitForReadback(allowed: allowed) {
            let state = controls(conn, count: count)
            guard state.complete, fanCount(conn) == count else { return false }
            return targets.allSatisfy { i, rpm in
                guard state.manual(i) == true, let actual = value(conn, "F\(i)Tg") else { return false }
                return FanReading.matches(actual, rpm)
            }
        }
        return verified ? .ok : .readback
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

/// Bir bağlantıda tek ASCII satırı. Süre sınırı her kısmi okumada baştan başlamaz.
private enum FanSocket {
    static let limit = 128
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func configure(_ fd: Int32, seconds: Int) -> Bool {
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
            && setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0
            && setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0
    }

    static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    static func connected(_ fd: Int32) -> Bool {
        var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        // İkinci mesaj, EOF veya hata varsa devam eden manuel yazımı iptal et.
        while poll(&item, 1, 0) < 0 {
            if errno != EINTR { return false }
        }
        return item.revents == 0
    }

    private static func ready(_ fd: Int32, _ events: Int32, until deadline: TimeInterval) -> Bool {
        var item = pollfd(fd: fd, events: Int16(events), revents: 0)
        while !Task.isCancelled {
            let remaining = deadline - now
            guard remaining > 0 else { return false }
            let result = poll(&item, 1, Int32(min(100, ceil(remaining * 1000))))
            if result > 0 {
                return item.revents & item.events != 0 || (events == POLLIN && item.revents & Int16(POLLHUP) != 0)
            }
            if result < 0 && errno != EINTR { return false }
        }
        return false
    }

    static func writeLine(_ line: String, to fd: Int32, until deadline: TimeInterval) -> Bool {
        let bytes = Array(line.utf8) + [10]
        guard bytes.count <= limit, bytes.dropLast().allSatisfy({ (32...126).contains($0) }) else { return false }
        return bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                guard ready(fd, POLLOUT, until: deadline) else { return false }
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 { offset += n; continue }
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                return false
            }
            return true
        }
    }

    // Yalnızca tek bir LF/CRLF sonlandırıcısını ayır. Boşluklar ve ek satırlar protokolün parçası değildir.
    private static func payload(_ bytes: [UInt8]) -> String? {
        guard bytes.last == 10 else { return nil }
        var body = bytes.dropLast()
        if body.last == 13 { body = body.dropLast() }
        guard !body.isEmpty, body.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return String(decoding: body, as: UTF8.self)
    }

    static func readLine(from fd: Int32, until deadline: TimeInterval, requireEOF: Bool = false) -> String? {
        var bytes: [UInt8] = []
        var block = [UInt8](repeating: 0, count: limit + 1)
        while ready(fd, POLLIN, until: deadline) {
            let n = block.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            if n == 0 && requireEOF { return payload(bytes) }
            guard n > 0, bytes.count + n <= limit, bytes.last != 10 else { return nil }
            bytes.append(contentsOf: block.prefix(n))
            if bytes.last == 10 && !requireEOF { return payload(bytes) }
            if bytes.dropLast().contains(10) { return nil }
        }
        return nil
    }
}

enum FanDaemon {
    // Soket adı yalnızca root'un yazabildiği dizinde. İkinci süreç canlı soketi silemez.
    private static let socketPath = "/var/run/supurgec-fan.sock"

    private static func lock() -> Int32 {
        open(socketPath + ".lock", O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
    }

    private static func removeSocket() -> Bool {
        var info = stat()
        guard lstat(socketPath, &info) == 0 else { return errno == ENOENT }
        return info.st_mode & S_IFMT == S_IFSOCK && unlink(socketPath) == 0
    }

    // İlk v9, opsiyonel anahtar okunamadığında stop isteğini de reddedebiliyor.
    // Yalnızca doğrulanmış eski soket sahibini, otomatik dönüşten sonra durdur.
    private static func stopPreviousBuild(legacy: Bool = false) -> Bool {
        var owner: ProcessIdentity?
        let path = legacy ? legacyPath : socketPath
        let reply = exchange("ping", path: path, timeoutSeconds: 2) { fd in
            var pid: pid_t = 0
            var size = socklen_t(MemoryLayout<pid_t>.size)
            if getsockopt(fd, 0, LOCAL_PEERPID, &pid, &size) == 0, pid > 1, pid != getpid() {
                owner = ProcessIdentity.capture(pid)
            }
        }
        let expectedPath = legacy ? "/usr/local/libexec/supurgec-smc-helper" : SMCBridge.helperPath
        guard reply == "PONG v8" || reply == (legacy ? "PONG v7" : "PONG v9"),
              let owner, owner.uid == 0, owner.path == expectedPath,
              let conn = SMCBridge.openConnection() else { return false }
        defer { IOServiceClose(conn) }
        guard SMCBridge.setAutoMode(conn), owner.current, Darwin.kill(owner.pid, SIGTERM) == 0 else { return false }
        for _ in 0..<50 {
            if !owner.current { return true }
            usleep(20_000)
        }
        return false
    }

    static func stopForRemoval() -> Bool {
        guard geteuid() == 0 else { return false }
        var previousBuild = legacyRunning()
        if previousBuild && !stopPreviousBuild(legacy: true) { return false }
        var token = lock()
        if token < 0 {
            guard errno == EWOULDBLOCK else { return false }
            if send("stop", timeoutSeconds: 8) != "OK" {
                guard stopPreviousBuild() else { return false }
                previousBuild = true
            }
            for _ in 0..<50 {
                token = lock()
                if token >= 0 { break }
                usleep(20_000)
            }
        }
        guard token >= 0 else { return false }
        defer { close(token) }
        if previousBuild {
            guard let conn = SMCBridge.openConnection() else { return false }
            defer { IOServiceClose(conn) }
            guard SMCBridge.setAutoMode(conn) else { return false }
        }
        return removeSocket()
    }

    static func serve() -> Int32 {
        guard geteuid() == 0, let owner = uid_t(ProcessInfo.processInfo.environment["SUDO_UID"] ?? ""),
              owner > 0, owner != uid_t.max else { return 1 }
        let token = lock()
        guard token >= 0 else { return 1 }
        defer { close(token) }
        // İzin kaldırılırken sudo'dan geçmiş fakat henüz kilidi almamış süreç de durmalı.
        guard FileManager.default.fileExists(atPath: Shell.sudoersPath), removeSocket() else { return 1 }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return 1 }
        defer { close(fd) }
        let address = fanDaemonMakeSockaddr(socketPath)
        let mask = umask(0o177)
        let status = withUnsafePointer(to: address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(mask)
        guard status == 0 else { return 1 }
        defer { _ = removeSocket() }
        guard fchownat(AT_FDCWD, socketPath, owner, 0, AT_SYMLINK_NOFOLLOW) == 0,
              fchmodat(AT_FDCWD, socketPath, 0o600, AT_SYMLINK_NOFOLLOW) == 0,
              listen(fd, 8) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return 1 }

        var session = Session()
        defer { session.closeConnection() }
        while true {
            session.checkSafety()
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&item, 1, session.monitoring ? 1000 : -1)
            if result == 0 || (result < 0 && errno == EINTR) { continue }
            guard result > 0, item.revents & Int16(POLLIN) != 0 else { return 1 }
            let client = accept(fd, nil, nil)
            guard client >= 0 else {
                if errno == EAGAIN || errno == EINTR || errno == ECONNABORTED { continue }
                return 1
            }
            defer { close(client) }
            guard FanSocket.configure(client, seconds: 2), let uid = FanSocket.peerUID(client),
                  uid == owner || uid == 0,
                  let line = FanSocket.readLine(from: client, until: FanSocket.now + 2) else { continue }
            let reply = session.handle(line, client: client, root: uid == 0)
            let delivered = FanSocket.writeLine(reply, to: client, until: FanSocket.now + 2)
            if reply == "OK" && line == "stop" { return 0 }
            if !delivered && session.monitoring { session.restore() }
        }
    }

    private struct Session {
        private var connection: io_connect_t?
        private var controller: pid_t?
        private var retryAuto = false
        private var thermal = FanThermalGuard()
        private var lastCheck = -Double.infinity
        var monitoring: Bool { controller != nil || retryAuto }

        mutating func closeConnection() {
            if monitoring { restore() }
            if let connection { IOServiceClose(connection) }
            connection = nil
        }

        private mutating func healthyConnection() -> io_connect_t? {
            if let connection {
                if SMCBridge.fanCount(connection) != nil { return connection }
                IOServiceClose(connection)
                self.connection = nil
            }
            guard let fresh = SMCBridge.openConnection() else { return nil }
            guard SMCBridge.fanCount(fresh) != nil else { IOServiceClose(fresh); return nil }
            connection = fresh
            return fresh
        }

        @discardableResult
        mutating func restore() -> Bool {
            controller = nil
            retryAuto = !(healthyConnection().map { SMCBridge.setAutoMode($0) } ?? false)
            return !retryAuto
        }

        private mutating func safe(_ conn: io_connect_t, force: Bool = false) -> Bool {
            if force || FanSocket.now - lastCheck >= 1 {
                thermal.update(peak: ThermalHardwareReader.cpuPeak(conn))
                lastCheck = FanSocket.now
            }
            return !thermal.blocked
        }

        mutating func checkSafety() {
            guard monitoring else { return }
            guard !retryAuto, let controller, kill(controller, 0) == 0,
                  let conn = healthyConnection(), safe(conn) else { restore(); return }
        }

        mutating func handle(_ line: String, client: Int32, root: Bool) -> String {
            if line == "auto" || (root && line == "stop") {
                return restore() ? "OK" : FanCommandResult.restore.rawValue
            }
            guard let conn = healthyConnection(), let count = SMCBridge.fanCount(conn) else { return FanCommandResult.noSMC.rawValue }
            if line == "ping" { return SMCBridge.pong }
            guard count > 0 else { return FanCommandResult.noFans.rawValue }
            let parts = line.components(separatedBy: " ")
            var targets: [(Int, Double)] = []
            if parts.count == 3, parts[0] == "set", let index = Int(parts[1]),
               (0..<count).contains(index), let rpm = Double(parts[2]), rpm.isFinite {
                targets = [(index, rpm)]
            } else if parts.count == 2, parts[0] == "setall", let ratio = Double(parts[1]),
                      ratio.isFinite, (0...1).contains(ratio) {
                for i in 0..<count {
                    guard let range = SMCBridge.limits(conn, i) else { return FanCommandResult.limits.rawValue }
                    targets.append((i, range.lowerBound + (range.upperBound - range.lowerBound) * ratio))
                }
            } else { return FanCommandResult.invalid.rawValue }

            var pid: pid_t = 0
            var length = socklen_t(MemoryLayout<pid_t>.size)
            guard !retryAuto else { return FanCommandResult.restore.rawValue }
            guard getsockopt(client, 0, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else {
                return FanCommandResult.peer.rawValue
            }
            guard safe(conn, force: true) else { restore(); return FanCommandResult.thermal.rawValue }
            let result = SMCBridge.setTargets(conn, targets: targets, allowed: {
                FanSocket.connected(client) && self.safe(conn)
            })
            // Kısmi yazım, istemci kaybı ve termal iptal aynı geri alma yolunu kullanır.
            guard result == .ok, FanSocket.connected(client), safe(conn, force: true) else {
                let failure: FanCommandResult = thermal.blocked ? .thermal : (result == .ok ? .transport : result)
                return restore() ? failure.rawValue : FanCommandResult.restore.rawValue
            }
            controller = pid
            return "OK"
        }
    }

    private static let legacyPath = "/tmp/supurgec-fan.sock"

    static func legacyRunning() -> Bool {
        var info = stat()
        guard lstat(legacyPath, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return false }
        let response = exchange("ping", path: legacyPath, timeoutSeconds: 1)
        return response == "PONG v8" || response == "PONG v7"
    }

    static func send(_ command: String, timeoutSeconds: Int = 40) -> String? {
        exchange(command, path: socketPath, timeoutSeconds: timeoutSeconds)
    }

    static func restoreLegacyFans() -> Bool {
        // v8 yanıtı yazımdan sonra EOF bekler. Başarı cevabı tek başına donanımı doğrulamaz.
        exchange("auto", path: legacyPath, timeoutSeconds: 1) == "OK"
            && SMCBridge.manualLock() == false
    }

    private static func exchange(_ command: String, path: String, timeoutSeconds: Int,
                                 inspectPeer: (Int32) -> Void = { _ in }) -> String? {
        guard !Task.isCancelled else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard FanSocket.configure(fd, seconds: min(timeoutSeconds, 2)) else { return nil }
        let address = fanDaemonMakeSockaddr(path)
        let until = FanSocket.now + Double(timeoutSeconds)
        let result = withUnsafePointer(to: address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0, FanSocket.peerUID(fd) == 0 else { return nil }
        inspectPeer(fd)
        guard FanSocket.writeLine(command, to: fd, until: until) else { return nil }
        if path != socketPath && shutdown(fd, SHUT_WR) != 0 { return nil }
        return FanSocket.readLine(from: fd, until: until, requireEOF: true)
    }

    static func isCurrentVersionRunning() -> Bool {
        send("ping", timeoutSeconds: 2) == SMCBridge.pong
    }

    static func start() -> Bool {
        guard !Task.isCancelled else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = Shell.FanInvocation.serve.sudoArguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let until = FanSocket.now + 3
        while !Task.isCancelled && FanSocket.now < until {
            if isCurrentVersionRunning() { return true }
            if !process.isRunning { break }
            usleep(100_000)
        }
        return false
    }
}

// MARK: - Canlı Fan ve Termal Sensör Okuyucu

enum ThermalHardwareReader {
    // CoreFoundation Create/Copy kurallı (+1 retain döndüren) C fonksiyonları için ham işaretçi imzaları:
    // Swift @convention(c) -> CFTypeRef? kullanıldığında fazladan retain eklendiği için UnsafeMutableRawPointer?
    // döndürülüp Unmanaged<...>.fromOpaque(...).takeRetainedValue() ile sahiplik sızıntısız devralınır.
    private typealias IOHIDEventSystemClientCreateFunc = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias IOHIDEventSystemClientSetMatchingFunc = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
    private typealias IOHIDEventSystemClientCopyServicesFunc = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    private typealias IOHIDServiceClientCopyPropertyFunc = @convention(c) (UnsafeRawPointer, CFString) -> UnsafeMutableRawPointer?
    private typealias IOHIDServiceClientCopyEventFunc = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias IOHIDEventGetFloatValueFunc = @convention(c) (UnsafeRawPointer, Int32) -> Double

    private struct HIDSymbols {
        let create: IOHIDEventSystemClientCreateFunc
        let setMatch: IOHIDEventSystemClientSetMatchingFunc
        let copyServices: IOHIDEventSystemClientCopyServicesFunc
        let copyProp: IOHIDServiceClientCopyPropertyFunc
        let copyEvent: IOHIDServiceClientCopyEventFunc
        let getFloat: IOHIDEventGetFloatValueFunc
    }

    private static let hidSymbols: HIDSymbols? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let copyServSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let copyPropSym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let copyEventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let getFloatSym = dlsym(handle, "IOHIDEventGetFloatValue") else {
            return nil
        }
        return HIDSymbols(
            create: unsafeBitCast(createSym, to: IOHIDEventSystemClientCreateFunc.self),
            setMatch: unsafeBitCast(matchSym, to: IOHIDEventSystemClientSetMatchingFunc.self),
            copyServices: unsafeBitCast(copyServSym, to: IOHIDEventSystemClientCopyServicesFunc.self),
            copyProp: unsafeBitCast(copyPropSym, to: IOHIDServiceClientCopyPropertyFunc.self),
            copyEvent: unsafeBitCast(copyEventSym, to: IOHIDServiceClientCopyEventFunc.self),
            getFloat: unsafeBitCast(getFloatSym, to: IOHIDEventGetFloatValueFunc.self)
        )
    }()

    struct Snapshot: Sendable {
        let cpuAverage: Double?
        let cpuMax: Double?
        let gpuAverage: Double?
        let ssdTemp: Double?
        let batteryTemp: Double?
        let sensors: [ThermalSensorReading]
        let fans: [FanReading]
        let manualLock: Bool?
        let sampledAt: TimeInterval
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

    fileprivate static func cpuPeak(_ conn: io_connect_t) -> Double? {
        var readings = sampleIOHIDSensors().filter { $0.category == .cpu }.map(\.celsius)
        for item in smcSensorCandidates where item.category == .cpu {
            if let value = SMCBridge.value(conn, item.key), (16...118).contains(value) { readings.append(value) }
        }
        return readings.max()
    }

    static func sample() -> Snapshot {
        let sampledAt = ProcessInfo.processInfo.systemUptime
        var manualLock: Bool?
        var sensors: [ThermalSensorReading] = []
        var fans: [FanReading] = []

        if let conn = SMCBridge.openConnection() {
            defer { IOServiceClose(conn) }

            let count = SMCBridge.fanCount(conn)
            let fanCount = count ?? 0
            let state = SMCBridge.controls(conn, count: fanCount)
            if count != nil { manualLock = state.locked }
            for i in 0..<fanCount {
                guard let ac = SMCBridge.value(conn, "F\(i)Ac"), (0...65535).contains(ac),
                      let range = SMCBridge.limits(conn, i),
                      let tg = SMCBridge.value(conn, "F\(i)Tg"), (0...65535).contains(tg),
                      let isManual = state.manual(i) else { continue }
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
                    actualRPM: ac,
                    minRPM: range.lowerBound,
                    maxRPM: range.upperBound,
                    targetRPM: tg,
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

        // 3. IOHIDEventSystem PMU sensörleri (M1/M2/M3/M4 PMU tdie/tdev, NAND ve batarya sensörleri her zaman okunur)
        let hidSensors = sampleIOHIDSensors()
        for h in hidSensors {
            if !sensors.contains(where: { $0.id == h.id }) {
                sensors.append(h)
            }
        }

        let cpuReadings = sensors.filter { $0.category == .cpu }.map(\.celsius)
        let gpuReadings = sensors.filter { $0.category == .gpu }.map(\.celsius)
        let ssdReadings = sensors.filter { $0.category == .storage }.map(\.celsius)
        let batReadings = sensors.filter { $0.category == .battery }.map(\.celsius)

        let cpuAvg: Double? = cpuReadings.isEmpty ? nil : (cpuReadings.reduce(0, +) / Double(cpuReadings.count))
        let cpuMax: Double? = cpuReadings.max()
        let gpuAvg: Double? = gpuReadings.isEmpty ? nil : (gpuReadings.reduce(0, +) / Double(gpuReadings.count))
        let ssdAvg: Double? = ssdReadings.isEmpty ? nil : (ssdReadings.reduce(0, +) / Double(ssdReadings.count))
        let batAvg: Double? = batReadings.isEmpty ? nil : (batReadings.reduce(0, +) / Double(batReadings.count))

        return Snapshot(
            cpuAverage: cpuAvg,
            cpuMax: cpuMax,
            gpuAverage: gpuAvg,
            ssdTemp: ssdAvg,
            batteryTemp: batAvg,
            sensors: sensors,
            fans: fans,
            manualLock: manualLock,
            sampledAt: sampledAt
        )
    }

    private static func sampleIOHIDSensors() -> [ThermalSensorReading] {
        guard let sym = hidSymbols,
              let rawClient = sym.create(kCFAllocatorDefault) else {
            return []
        }
        // +1 Create sahipliğini ARC'ye devret (fonksiyon bitiminde otomatik CFRelease edilir, Mach portu sızmaz)
        let clientObj = Unmanaged<CFTypeRef>.fromOpaque(rawClient).takeRetainedValue()
        let match: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]

        return withExtendedLifetime(clientObj) {
            sym.setMatch(rawClient, match as CFDictionary)
            guard let rawServices = sym.copyServices(rawClient) else { return [] }
            // +1 Copy sahipliğini ARC'ye devret
            let servicesArray = Unmanaged<CFArray>.fromOpaque(rawServices).takeRetainedValue()
            let serviceCount = CFArrayGetCount(servicesArray)

            var results: [ThermalSensorReading] = []
            var seenProducts = Set<String>()

            for idx in 0..<serviceCount {
                guard let servicePtr = CFArrayGetValueAtIndex(servicesArray, idx) else { continue }

                guard let rawProp = sym.copyProp(servicePtr, "Product" as CFString) else { continue }
                let propObj = Unmanaged<CFTypeRef>.fromOpaque(rawProp).takeRetainedValue()
                guard CFGetTypeID(propObj) == CFStringGetTypeID(),
                      let rawName = propObj as? String,
                      !rawName.isEmpty,
                      !rawName.contains("tcal"),
                      !seenProducts.contains(rawName) else {
                    continue
                }

                guard let rawEvent = sym.copyEvent(servicePtr, 15, 0, 0) else { continue }
                let eventObj = Unmanaged<CFTypeRef>.fromOpaque(rawEvent).takeRetainedValue()
                let val = withExtendedLifetime(eventObj) {
                    sym.getFloat(rawEvent, 15 << 16)
                }
                guard val >= 16.0 && val <= 118.0 else { continue }
                seenProducts.insert(rawName)

                let lowerName = rawName.lowercased()
                if lowerName.contains("nand") {
                    results.append(ThermalSensorReading(
                        id: "hid.\(rawName)",
                        name: "Apple NAND SSD Çipi",
                        rawKey: "NAND",
                        category: .storage,
                        celsius: val
                    ))
                } else if rawName.hasPrefix("PMU tdie") {
                    let num = rawName.replacingOccurrences(of: "PMU tdie", with: "").trimmingCharacters(in: .whitespaces)
                    results.append(ThermalSensorReading(
                        id: "hid.\(rawName)",
                        name: "SoC Çekirdek Die \(num)",
                        rawKey: "tdie\(num)",
                        category: .cpu,
                        celsius: val
                    ))
                } else if rawName.hasPrefix("PMU tdev") {
                    let num = rawName.replacingOccurrences(of: "PMU tdev", with: "").trimmingCharacters(in: .whitespaces)
                    results.append(ThermalSensorReading(
                        id: "hid.\(rawName)",
                        name: "Grafik / SoC Kümesi \(num)",
                        rawKey: "tdev\(num)",
                        category: .gpu,
                        celsius: val
                    ))
                } else if lowerName.contains("battery") {
                    results.append(ThermalSensorReading(
                        id: "hid.\(rawName)",
                        name: "Batarya Sensörü",
                        rawKey: "BAT",
                        category: .battery,
                        celsius: val
                    ))
                }
            }
            return results
        }
    }
}
