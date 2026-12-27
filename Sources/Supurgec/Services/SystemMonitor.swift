import Foundation
import Combine
import AppKit
import SwiftUI
import Darwin
import SystemConfiguration

struct NetworkSession {
    struct Counters {
        let index: UInt16
        let inB: UInt64
        let outB: UInt64
    }

    private var previous: [String: Counters] = [:]
    private var previousTime: TimeInterval?
    private(set) var received: UInt64 = 0
    private(set) var sent: UInt64 = 0

    mutating func sample(_ current: [String: Counters], at now: TimeInterval) -> (down: Double, up: Double) {
        if let previousTime, now <= previousTime { return (0, 0) }
        defer { previous = current; previousTime = now }
        guard let then = previousTime else { return (0, 0) }

        var deltaIn: UInt64 = 0
        var deltaOut: UInt64 = 0
        for (name, value) in current {
            guard let old = previous[name], value.index == old.index else { continue }
            if value.inB >= old.inB { deltaIn += min(UInt64.max - deltaIn, value.inB - old.inB) }
            if value.outB >= old.outB { deltaOut += min(UInt64.max - deltaOut, value.outB - old.outB) }
        }
        received += min(UInt64.max - received, deltaIn)
        sent += min(UInt64.max - sent, deltaOut)
        let elapsed = now - then
        return (Double(deltaIn) / elapsed, Double(deltaOut) / elapsed)
    }
}

/// Hızlı sayaçlar ve ayrıntılı okumalar aynı zamanlayıcıyı paylaşır.
struct MonitorCadence {
    let interval: TimeInterval
    let detailInterval: TimeInterval
    private var elapsed: TimeInterval = 0

    init(selection: MenuBarSettings.Selection, interactive: Bool, refreshInterval: TimeInterval) {
        detailInterval = interactive ? refreshInterval : max(3, refreshInterval)
        interval = selection.showCPU || selection.showRAM || selection.showNetwork ? 1 : detailInterval
    }

    mutating func detailsDue() -> Bool {
        elapsed += interval
        guard elapsed >= detailInterval else { return false }
        elapsed = 0
        return true
    }

    @MainActor
    func start(_ tick: @escaping @MainActor @Sendable () -> Void) -> Timer {
        let timer = Timer(fire: Date(timeIntervalSinceNow: interval), interval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

struct TopConsumer: Identifiable {
    let pid: Int32
    let name: String
    let subtitle: String
    let cpu: Double
    let memoryBytes: Int64
    var icon: NSImage?
    let id: String
}

struct SpeedTestResult {
    let downloadMbps: Double
    let uploadMbps: Double
    let idlePingMs: Double?
    let rpm: Int?
    let interfaceName: String
    let timestamp: Date

    var bufferbloatLabel: String {
        guard let rpm else { return "Ölçüldü" }
        if rpm >= 1000 { return "Mükemmel (Sıfıra Yakın Bufferbloat)" }
        if rpm >= 400 { return "İyi (Düşük-Orta Bufferbloat)" }
        return "Yüksek Bufferbloat"
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()

    @Published var cpuPercentInt: Int = 0
    let menuBarDidUpdate = PassthroughSubject<Void, Never>()

    @Published var cpu: Double = 0
    @Published var cpuUser: Double = 0
    @Published var cpuSystem: Double = 0
    @Published var cpuIdle: Double = 1
    @Published var loadAverage: (Double, Double, Double) = (0, 0, 0)
    @Published var coreLoads: [Double] = []
    let coreCount: Int = ProcessInfo.processInfo.activeProcessorCount
    let cpuBrand: String = SystemMonitor.readSysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
    let perfCoreCount: Int = SystemMonitor.readSysctlInt("hw.perflevel0.logicalcpu")
    let effCoreCount: Int = SystemMonitor.readSysctlInt("hw.perflevel1.logicalcpu")
    let pageSizeBytes: Int = Int(sysconf(_SC_PAGESIZE))

    @Published var memoryUsed: Double = 0
    @Published var memoryTotal: Double = Double(ProcessInfo.processInfo.physicalMemory)
    @Published var memApp: Double = 0
    @Published var memWired: Double = 0
    @Published var memCompressed: Double = 0
    @Published var memCached: Double = 0
    @Published var memFree: Double = 0
    @Published var swapUsed: Double = 0
    @Published var swapTotal: Double = 0
    @Published var pageIns: UInt64 = 0
    @Published var pageOuts: UInt64 = 0

    @Published var diskUsed: Double = 0
    @Published var diskTotal: Double = 1
    @Published var diskFreeImmediate: Double = 0
    @Published var diskPurgeable: Double = 0
    @Published var volumeName: String = "Macintosh HD"
    @Published var fileSystemFormat: String = "APFS"

    @Published var netIn: Double = 0
    @Published var netOut: Double = 0
    @Published var totalNetIn: UInt64 = 0
    @Published var totalNetOut: UInt64 = 0
    @Published var localIP: String = "—"
    @Published private(set) var activeInterface: String = "—"
    @Published private(set) var activeVPNInterfaces: [String] = []
    @Published private(set) var networkRevision: UInt64 = 0
    var vpnTunnelActive: Bool { !activeVPNInterfaces.isEmpty }
    @Published var netInHistory: [Double] = Array(repeating: 0, count: 60)
    @Published var netOutHistory: [Double] = Array(repeating: 0, count: 60)
    @Published var peakNetIn: Double = 1024
    @Published var peakNetOut: Double = 1024

    @Published var cpuHistory: [Double] = Array(repeating: 0, count: 60)

    // Canlı Sıcaklık ve Fan Verileri (AppleSMC & IOHIDEventSystem)
    @Published var cpuTemperature: Double? = nil
    @Published var cpuMaxTemperature: Double? = nil
    @Published var gpuTemperature: Double? = nil
    @Published var ssdTemperature: Double? = nil
    @Published var batteryTemperature: Double? = nil
    @Published var thermalSensors: [ThermalSensorReading] = []
    @Published var fans: [FanReading] = []
    @Published var cpuTempHistory: [Double] = []
    @Published var gpuTempHistory: [Double] = []
    @Published private(set) var activeFanPreset: FanControlPreset?
    @Published private var commandTask: Task<Void, Never>?
    @Published private var emergencyTask: Task<Void, Never>?
    @Published private(set) var revokingHelper = false
    @Published private var stopping = false
    @Published private var thermalGuard = FanThermalGuard()
    @Published private var manualLock: Bool?
    @Published private var requiresAuto = false
    private var lastConfirmedManualLock = false
    private var writingManualTarget = false

    var isApplyingFanControl: Bool { commandTask != nil || emergencyTask != nil }
    var manualFanControlBlocked: Bool {
        thermalGuard.blocked || manualLock == nil || requiresAuto || emergencyTask != nil || stopping || revokingHelper
    }
    @Published var fanControlMessage: String?

    // Süpürgeç anlık işlem ve öz tüketim verileri
    @Published var currentActivity: String = "Hazır · Sistem İzleniyor"
    @Published var isBusyTaskRunning: Bool = false
    @Published var selfCPUPercent: Double = 0
    @Published var selfMemoryBytes: Int64 = 0
    @Published var selfDiskReadBytes: UInt64 = 0
    @Published var selfDiskWriteBytes: UInt64 = 0
    @Published var selfDiskSpeedBps: Double = 0

    // Kararlı en çok kaynak kullanan uygulamalar
    @Published var topCPUConsumers: [TopConsumer] = []
    @Published var topMemConsumers: [TopConsumer] = []
    @Published var refreshingConsumers: Bool = false

    // Üst menü çubuğu Ağ sekmesi için canlı uygulama trafiği
    @Published var topNetworkConsumers: [AppNetworkUsage] = []
    @Published var refreshingNetworkConsumers: Bool = false
    private var netIconCache: [String: NSImage] = [:]

    // Hız testi
    @Published var speedTesting = false
    @Published var speedTestStatus = ""
    @Published var lastSpeedTest: SpeedTestResult?
    @Published var speedTestError: String?

    var memoryRatio: Double { memoryTotal > 0 ? memoryUsed / memoryTotal : 0 }
    var compressedRatio: Double { memoryTotal > 0 ? memCompressed / memoryTotal : 0 }
    var diskRatio: Double { diskTotal > 0 ? diskUsed / diskTotal : 0 }

    enum MemoryPressureState {
        case low
        case moderate
        case high
    }

    var memoryPressureState: MemoryPressureState {
        let ratio = memoryRatio
        let compRatio = compressedRatio
        if swapUsed > 1.5 * 1024 * 1024 * 1024 || ratio >= 0.88 || compRatio >= 0.35 {
            return .high
        } else if swapUsed > 128 * 1024 * 1024 || ratio >= 0.72 || compRatio >= 0.20 {
            return .moderate
        }
        return .low
    }

    var memoryPressureTint: Color {
        switch memoryPressureState {
        case .low: return Theme.successGreen
        case .moderate: return Theme.warningAmber
        case .high: return Theme.dangerRed
        }
    }

    var memoryPressureBadgeText: String {
        switch memoryPressureState {
        case .low:
            return "Baskı: Düşük (Sağlıklı)"
        case .moderate:
            if swapUsed >= 64 * 1024 * 1024 {
                return "Baskı: Orta (Takas: \(swapUsed.formattedMemory))"
            }
            return "Baskı: Orta (Yoğun)"
        case .high:
            if swapUsed >= 64 * 1024 * 1024 {
                return "Baskı: Yüksek (Takas: \(swapUsed.formattedMemory))"
            }
            return "Baskı: Yüksek (Sıkışık)"
        }
    }

    var memoryPressureShortDescription: String {
        switch memoryPressureState {
        case .low:
            return "macOS hız için boş belleği dosya önbelleği olarak hazır tutar. Takas \(swapUsed.formattedMemory) iken bellek alanı gayet rahattır."
        case .moderate:
            return "RAM kullanımı yüksek (%\(Int((memoryRatio * 100).rounded()))). macOS yer açmak için \(memCompressed.formattedMemory) belleği sıkıştırıyor\(swapUsed >= 64 * 1024 * 1024 ? " ve \(swapUsed.formattedMemory) takas kullanıyor" : "")."
        case .high:
            return "Fiziksel RAM sınırına yaklaşıldı (%\(Int((memoryRatio * 100).rounded())) dolu, \(memCompressed.formattedMemory) sıkıştırılmış). RAM boşaltmanız veya ağır uygulamaları kapatmanız önerilir."
        }
    }

    var memoryPressureDetailInfo: (label: String, color: Color, summary: String) {
        switch memoryPressureState {
        case .low:
            return (
                "Sağlıklı · Düşük Baskı",
                Theme.successGreen,
                "Bellek alanı gayet rahat. macOS boşta kalan RAM'i dosya önbelleği olarak değerlendirip uygulamalarınızın anında açılmasını sağlıyor."
            )
        case .moderate:
            return (
                "Dengeli · Orta Yoğunluk",
                Theme.warningAmber,
                "RAM doluluk oranı yüksek ve macOS çoklu görevi dengelemek için \(memCompressed.formattedMemory) pasif belleği sıkıştırıyor\(swapUsed >= 64 * 1024 * 1024 ? " (Takas: \(swapUsed.formattedMemory))" : ""). Ağır işlerde RAM boşaltabilirsiniz."
            )
        case .high:
            return (
                "Yüksek Bellek Baskısı",
                Theme.dangerRed,
                "Fiziksel RAM yoğun dolu (\(memCompressed.formattedMemory) sıkıştırılmış\(swapUsed >= 64 * 1024 * 1024 ? ", \(swapUsed.formattedMemory) SSD takas" : "")). Kullanmadığınız ağır uygulamaları kapatmanız veya RAM boşaltmanız hız kazandırır."
            )
        }
    }

    private var activeTaskStack: [String] = []
    private var clearBannerTask: Task<Void, Never>?
    private var latestCPU = (totalUsed: 0.0, user: 0.0, system: 0.0, idle: 1.0)
    private var prevTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    private var prevCoreTicks: [(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)] = []
    private var networkSession = NetworkSession()
    private var netDynamicStore: SCDynamicStore?
    private var primaryInterface: String?
    private var interfaceAddresses: [String: String] = [:]
    private var pendingNetworkChange: Task<Void, Never>?
    private var prevSelfUsage: (cpuSec: Double, diskIO: UInt64, at: Date)?
    private var timer: Timer?
    private var cadence: MonitorCadence?
    private static let thermalSampleQueue = DispatchQueue(label: "com.eso.supurgec.thermal-sample", qos: .utility)
    private var activeConsumers = 0
    private var isSamplingThermal = false
    private var isSamplingConsumers = false
    private var isSamplingNetworkConsumers = false
    private var lastThermalSample = -Double.infinity

    private enum PendingFanAction {
        case preset(FanControlPreset)
        case customRPM(fanIndex: Int, rpm: Double)
    }
    private var pendingFanAction: PendingFanAction?
    private var fanSliderDebounce: Task<Void, Never>?

    private init() {
        observeNetworkChanges()
        updateFull()
        scheduleTimer()
    }

    // MARK: - Merkezi İşlem Durumu (Neye Göre Aktif / Hazır)

    func beginTask(_ title: String) {
        clearBannerTask?.cancel()
        activeTaskStack.append(title)
        currentActivity = title
        isBusyTaskRunning = true
    }

    func updateTask(_ title: String) {
        if !activeTaskStack.isEmpty {
            activeTaskStack[activeTaskStack.count - 1] = title
        }
        currentActivity = title
        isBusyTaskRunning = true
    }

    func endTask(_ completionNotice: String? = nil) {
        if !activeTaskStack.isEmpty {
            activeTaskStack.removeLast()
        }
        if let current = activeTaskStack.last {
            currentActivity = current
            isBusyTaskRunning = true
        } else {
            isBusyTaskRunning = false
            if let notice = completionNotice {
                currentActivity = notice
                clearBannerTask?.cancel()
                clearBannerTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2.2))
                    guard !Task.isCancelled, let self, self.activeTaskStack.isEmpty else { return }
                    self.currentActivity = "Hazır · Sistem İzleniyor"
                }
            } else {
                currentActivity = "Hazır · Sistem İzleniyor"
            }
        }
    }

    // MARK: - Etkileşimli / Arka Plan Zamanlayıcısı

    func beginInteractiveSession() {
        activeConsumers += 1
        if activeConsumers == 1 {
            updateFull()
            scheduleTimer()
        }
    }

    func endInteractiveSession() {
        activeConsumers = max(0, activeConsumers - 1)
        if activeConsumers == 0 {
            scheduleTimer()
        }
    }

    func applyRefreshIntervalChange() {
        scheduleTimer()
    }

    private var needsFanMonitoring: Bool {
        manualLock != false || isApplyingFanControl || requiresAuto || (thermalGuard.blocked && cpuMaxTemperature != nil)
    }

    private func scheduleTimer() {
        let settings = MenuBarSettings.shared
        let detailed = activeConsumers > 0
        guard !stopping, detailed || settings.selection.hasMetrics || needsFanMonitoring else {
            timer?.invalidate()
            timer = nil
            cadence = nil
            return
        }
        let next = MonitorCadence(selection: settings.selection, interactive: detailed,
                                  refreshInterval: settings.refreshInterval)
        if cadence?.detailInterval != next.detailInterval || cadence?.interval != next.interval {
            cadence = next
        }
        // Pencere açılıp kapanınca bir saniyelik örnekleme döngüsünü baştan başlatma.
        if let timer, timer.isValid, timer.timeInterval == next.interval { return }
        timer?.invalidate()
        timer = next.start { [weak self] in self?.timerFired() }
    }

    private func timerFired() {
        guard !stopping, let detailsDue = cadence?.detailsDue() else { return }
        if detailsDue && activeConsumers > 0 {
            updateFull(fromTimer: true)
            return
        }

        let selection = MenuBarSettings.shared.selection
        if selection.showCPU { readCPU() }
        if selection.showRAM { readMemory(detailed: false) }
        if selection.showNetwork { readNetworkRates() }
        if detailsDue {
            if selection.showDisk { readDisk() }
            if selection.showTemperature || needsFanMonitoring {
                readThermalAndFans(notifyMenuBar: selection.showTemperature)
            }
        }
        if selection.hasMetrics { menuBarDidUpdate.send() }
    }

    private func readCPU() {
        latestCPU = sampleCPUTicks()
        let percent = Int((latestCPU.totalUsed * 100).rounded())
        if cpuPercentInt != percent { cpuPercentInt = percent }
    }

    func updateFull(fromTimer: Bool = false) {
        // Pencere açılışı ve elle yenileme, iki zamanlayıcı örneği arasındaki farkı bölmesin.
        let selection = MenuBarSettings.shared.selection
        let sampleCounters = fromTimer || timer == nil
        if sampleCounters || !selection.showCPU { readCPU() }
        if !fromTimer { refreshNetworkInterfaces() }
        if sampleCounters || !selection.showNetwork { readNetworkRates() }
        readMemory()

        cpu = latestCPU.totalUsed
        cpuUser = latestCPU.user
        cpuSystem = latestCPU.system
        cpuIdle = latestCPU.idle
        cpuHistory.append(cpu)
        if cpuHistory.count > 60 { cpuHistory.removeFirst() }
        samplePerCoreLoads()

        var avg = [Double](repeating: 0, count: 3)
        if getloadavg(&avg, 3) == 3 {
            loadAverage = (avg[0], avg[1], avg[2])
        }

        readSwap()
        readDisk()
        readThermalAndFans(notifyMenuBar: selection.showTemperature)
        netInHistory.append(netIn)
        if netInHistory.count > 60 { netInHistory.removeFirst() }
        netOutHistory.append(netOut)
        if netOutHistory.count > 60 { netOutHistory.removeFirst() }
        peakNetIn = max(1024, netInHistory.max() ?? 1024)
        peakNetOut = max(1024, netOutHistory.max() ?? 1024)
        readSelfResources()
        menuBarDidUpdate.send()
    }

    // MARK: - Sıcaklık ve Fan Okuma / Kontrol (Arka Plan Kuyruğunda — @MainActor Bloklamaz!)

    /// ~90 SMC çekirdek çağrısını ve IOHID okumalarını arka plan kuyruğunda çalıştırır; boşta veya çakışan çağrılarda kuyruk biriktirmez.
    func readThermalAndFans(notifyMenuBar: Bool = false) {
        guard !isSamplingThermal else { return }
        isSamplingThermal = true
        Self.thermalSampleQueue.async { [weak self] in
            let snap = ThermalHardwareReader.sample()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSamplingThermal = false
                self.applyThermalSnapshot(snap, notifyMenuBar: notifyMenuBar)
            }
        }
    }

    /// Fan hızı değişimi sonrasında güncel SMC durumunu asenkron olarak bekleyip uygular.
    func refreshThermalAndFansAsync() async {
        let snap = await withCheckedContinuation { continuation in
            Self.thermalSampleQueue.async {
                continuation.resume(returning: ThermalHardwareReader.sample())
            }
        }
        applyThermalSnapshot(snap, notifyMenuBar: MenuBarSettings.shared.selection.showTemperature)
    }

    private func applyThermalSnapshot(_ snap: ThermalHardwareReader.Snapshot, notifyMenuBar: Bool) {
        guard snap.sampledAt > lastThermalSample else { return }
        defer { scheduleTimer() }
        lastThermalSample = snap.sampledAt
        cpuTemperature = snap.cpuAverage
        cpuMaxTemperature = snap.cpuMax
        gpuTemperature = snap.gpuAverage
        ssdTemperature = snap.ssdTemp
        batteryTemperature = snap.batteryTemp
        thermalSensors = snap.sensors
        fans = snap.fans
        activeFanPreset = .observed(in: snap.fans, locked: snap.manualLock)
        manualLock = snap.manualLock
        if let manualLock { lastConfirmedManualLock = manualLock }
        thermalGuard.update(peak: snap.cpuMax)

        if let cpuAvg = snap.cpuAverage {
            cpuTempHistory.append(cpuAvg)
            if cpuTempHistory.count > 60 { cpuTempHistory.removeFirst() }
        }
        if let gpuAvg = snap.gpuAverage {
            gpuTempHistory.append(gpuAvg)
            if gpuTempHistory.count > 60 { gpuTempHistory.removeFirst() }
        }

        if notifyMenuBar {
            menuBarDidUpdate.send()
        }

        guard !stopping else { return }
        if thermalGuard.blocked {
            let wasApplying = writingManualTarget && commandTask?.isCancelled == false
            cancelFanCommands(keepAutomatic: true)
            if lastConfirmedManualLock || wasApplying {
                requiresAuto = true
            }
        }
        if requiresAuto && emergencyTask == nil {
            if manualLock == false && commandTask == nil {
                requiresAuto = false
            } else {
                triggerEmergencyThermalAutoRevert()
            }
        }
    }

    private func cancelFanCommands(keepAutomatic: Bool = false) {
        fanSliderDebounce?.cancel()
        fanSliderDebounce = nil
        pendingFanAction = nil
        if !keepAutomatic || writingManualTarget { commandTask?.cancel() }
    }

    /// Acil dönüş, bekleyen bir parola penceresinin veya kaydırıcı komutunun arkasında beklemez.
    private func triggerEmergencyThermalAutoRevert() {
        guard !stopping, emergencyTask == nil else { return }
        let reason = cpuMaxTemperature.map { String(format: "CPU %.0f°C", $0) } ?? "CPU sıcaklığı okunamadı"
        fanControlMessage = "⚠️ \(reason). Fanlar otomatik moda alınıyor."
        emergencyTask = Task {
            let restored = await Shell.restoreAutomaticFans(force: true)
            await refreshThermalAndFansAsync()
            // Başarısız dönüşü aynı çağrı zincirinde tekrarlama. Sonraki ölçüm yeniden deneyecek.
            requiresAuto = manualLock != false
            fanControlMessage = restored && !requiresAuto
                ? "⚠️ \(reason). Otomatik fan kontrolü doğrulandı."
                : "⚠️ \(reason). Otomatik fan kontrolü doğrulanamadı."
            emergencyTask = nil
            scheduleTimer()
        }
    }

    func stopFanCommandsForExit() -> Bool {
        stopping = true
        scheduleTimer()
        cancelFanCommands()
        return isApplyingFanControl || lastConfirmedManualLock || requiresAuto
    }

    func revokeHelperAuthorization() async -> Bool {
        guard !stopping, !revokingHelper else { return false }
        revokingHelper = true
        defer { revokingHelper = false }
        cancelFanCommands()
        let ok = await Shell.revokeHelperAuthorization()
        await refreshThermalAndFansAsync()
        return ok
    }

    func applyFanPreset(_ preset: FanControlPreset) {
        guard !stopping, !revokingHelper, preset != .custom, emergencyTask == nil,
              preset == .auto || (!manualFanControlBlocked && !fans.isEmpty) else { return }
        fanSliderDebounce?.cancel()
        pendingFanAction = .preset(preset)
        drainPendingFanActions()
    }

    func setCustomFanRPM(fanIndex: Int, rpm: Double) {
        fanSliderDebounce?.cancel()
        guard !manualFanControlBlocked, rpm.isFinite,
              let fan = fans.first(where: { $0.id == fanIndex }),
              (fan.minRPM...fan.maxRPM).contains(rpm) else { return }
        let target = min(fan.maxRPM, max(fan.minRPM, rpm.rounded()))
        pendingFanAction = .customRPM(fanIndex: fanIndex, rpm: target)
        drainPendingFanActions()
    }

    /// Kaydırıcı sürüklenirken hızlı art arda gelen değişimleri ~140ms ile birleştirir;
    /// yalnızca son değeri uygular (Stats gibi seri ve akıcı his).
    func setCustomFanRPMDebounced(fanIndex: Int, rpm: Double) {
        fanSliderDebounce?.cancel()
        guard !manualFanControlBlocked else { return }
        fanSliderDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            self?.setCustomFanRPM(fanIndex: fanIndex, rpm: rpm)
        }
    }

    private func drainPendingFanActions() {
        guard !stopping, !revokingHelper, !isApplyingFanControl, pendingFanAction != nil else { return }
        fanControlMessage = nil
        beginTask("Fan hızı uygulanıyor…")
        commandTask = Task {
            defer {
                writingManualTarget = false
                commandTask = nil
                scheduleTimer()
                endTask()
                if !stopping && !revokingHelper { drainPendingFanActions() }
            }
            while !Task.isCancelled, let action = pendingFanAction {
                pendingFanAction = nil
                let args: [String]
                switch action {
                case .preset(let preset):
                    guard preset == .auto || !manualFanControlBlocked else { continue }
                    updateTask("Fan: \(preset.title) uygulanıyor…")
                    switch preset {
                    case .auto: args = ["auto"]
                    case .silent: args = ["setall", "0"]
                    case .balanced: args = ["setall", "0.5"]
                    case .turbo: args = ["setall", "1"]
                    case .custom: continue
                    }
                case .customRPM(let index, let rpm):
                    guard !manualFanControlBlocked else { continue }
                    args = ["set", String(index), String(rpm)]
                }
                writingManualTarget = args != ["auto"]
                let result = await Shell.runSMCFanCommandPasswordlessOrSetup(args: args)
                guard result == .ok else {
                    await refreshThermalAndFansAsync()
                    guard !Task.isCancelled else { return }
                    pendingFanAction = nil
                    fanSliderDebounce?.cancel()
                    fanControlMessage = Self.fanStatusMessage(result)
                    return
                }
                let verified = await verifyFanAction(action)
                guard !Task.isCancelled else { return }
                fanControlMessage = verified ? "✓ Fan ayarı doğrulandı." : "Fan ayarı SMC üzerinden doğrulanamadı."
            }
        }
        scheduleTimer()
    }

    private func verifyFanAction(_ action: PendingFanAction) async -> Bool {
        // Komuttan önce sıraya giren bir sıcaklık örneği profil doğrulaması olamaz.
        let completedAt = ProcessInfo.processInfo.systemUptime
        for _ in 0..<4 {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return false }
            await refreshThermalAndFansAsync()
            guard !Task.isCancelled, !stopping else { return false }
            guard lastThermalSample > completedAt else { continue }
            switch action {
            case .preset(let preset):
                if activeFanPreset == preset { return true }
            case .customRPM(let index, let rpm):
                if manualLock == true && fans.contains(where: {
                    $0.id == index && $0.isManualMode && FanReading.matches($0.targetRPM, rpm)
                }) { return true }
            }
        }
        return false
    }

    private static func fanStatusMessage(_ status: FanCommandResult) -> String {
        switch status {
        case .ok: return "Fan ayarı doğrulandı."
        case .setup: return "Fan yardımcısı kurulamadı veya yönetici izni iptal edildi."
        case .start: return "Fan yardımcısı başlatılamadı. Yönetici yetkisini kontrol edin."
        case .incompatible: return "Fan yardımcısının sürümü veya yanıtı uyumsuz. Yetkiyi yenileyin."
        case .transport: return "Fan yardımcısından süresi içinde geçerli bir yanıt alınamadı."
        case .peer: return "Fan yardımcısı istemci sürecini doğrulayamadı."
        case .invalid: return "Geçersiz fan komutu."
        case .noSMC: return "AppleSMC bağlantısı kurulamadı."
        case .noFans: return "AppleSMC üzerinde aktif fan bulunamadı."
        case .limits: return "Fan sınırları okunamadı veya hedef devir aralık dışında."
        case .mode: return "Manuel fan modu doğrulanamadı (Ftst veya fan modu)."
        case .write: return "SMC fan hedef devrini kabul etmedi."
        case .readback: return "SMC üzerinden okunan fan modu veya hedef devri komutla eşleşmedi."
        case .restore: return "Otomatik fan kontrolüne dönüş doğrulanamadı. Yardımcı yeniden deniyor."
        case .thermal: return "Termal koruma etkin. Manuel fan komutu reddedildi."
        }
    }

    // MARK: - Gerçek Delta CPU Süreç Listesi (Zıplama Yapmaz, Toplam Yük İle Birebir Örtüşür!)

    func refreshTopConsumers(manual: Bool = false) {
        guard !isSamplingConsumers else { return }
        isSamplingConsumers = true
        if manual || topCPUConsumers.isEmpty {
            refreshingConsumers = true
        }
        let runningMap = OptimizationModel.buildRunningAppsMap()

        Task {
            let grouped = await ProcessSampler.shared.sampleGrouped(
                runningApps: runningMap,
                forceFreshWindow: manual,
                caller: "menubar"
            )

            // Kullanıcı uygulamalarını ve yalnızca kayda değer yük tüketen sistem servislerini göster
            let visible = grouped.filter { !$0.isSystemDaemon || $0.cpu >= 1.5 || $0.memoryMB >= 300 }

            let mapped: [TopConsumer] = visible.map { g in
                TopConsumer(
                    pid: g.pid,
                    name: g.name,
                    subtitle: g.helperCount > 1 ? "\(g.helperCount) süreç toplamı" : "",
                    cpu: g.cpu,
                    memoryBytes: g.memoryBytes,
                    icon: self.cachedIcon(for: g.bundlePath),
                    id: g.id
                )
            }

            self.topCPUConsumers = Array(
                mapped.sorted {
                    if $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
                    return $0.memoryBytes > $1.memoryBytes
                }.prefix(6)
            )

            self.topMemConsumers = Array(
                mapped.sorted {
                    if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                    return $0.cpu > $1.cpu
                }.prefix(6)
            )
            self.refreshingConsumers = false
            self.isSamplingConsumers = false
        }
    }

    // MARK: - Üst Menü Çubuğu Ağ Sekmesi İçin Canlı Uygulama Trafiği (Yalnızca Ağ Sekmesi Açıkken Çalışır)

    func refreshTopNetworkConsumers(manual: Bool = false) {
        guard !isSamplingNetworkConsumers else { return }
        isSamplingNetworkConsumers = true
        if manual || topNetworkConsumers.isEmpty {
            refreshingNetworkConsumers = true
        }
        let runningMap = OptimizationModel.buildRunningAppsMap()

        Task {
            let apps = await NetworkProcessSampler.shared.sampleApps(
                runningApps: runningMap,
                forceFreshWindow: manual,
                caller: "menubar"
            )
            let sorted = apps.sorted {
                let s0 = $0.activeSpeedBps >= 128 ? $0.activeSpeedBps : 0
                let s1 = $1.activeSpeedBps >= 128 ? $1.activeSpeedBps : 0
                if s0 != s1 {
                    return s0 > s1
                }
                return $0.totalCombinedBytes > $1.totalCombinedBytes
            }
            self.topNetworkConsumers = Array(sorted.prefix(6))
            self.refreshingNetworkConsumers = false
            self.isSamplingNetworkConsumers = false
        }
    }

    func cachedIcon(for bundlePath: String?) -> NSImage? {
        guard let bp = bundlePath, !bp.isEmpty else { return nil }
        if let img = netIconCache[bp] { return img }
        guard FileManager.default.fileExists(atPath: bp) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: bp)
        netIconCache[bp] = img
        return img
    }

    // MARK: - Dahili Hız ve Bufferbloat Testi

    func runSpeedTest() {
        guard !speedTesting else { return }
        lastSpeedTest = nil
        speedTesting = true
        speedTestError = nil
        beginTask("Ağ: Hız ve bufferbloat ölçülüyor…")
        speedTestStatus = "Apple CDN üzerinden indirme, yükleme ve gecikme ölçülüyor (~8 sn)…"

        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<SpeedTestResult, Error> in
                let res = Shell.run("/usr/bin/networkQuality", ["-c", "-M", "8"])
                guard res.status == 0, let data = res.output.data(using: .utf8),
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    return .failure(NSError(domain: "SpeedTest", code: Int(res.status),
                                            userInfo: [NSLocalizedDescriptionKey: "Hız testi tamamlanamadı. İnternet bağlantınızı kontrol edin."]))
                }
                let dlBits = (json["dl_throughput"] as? NSNumber)?.doubleValue ?? 0
                let ulBits = (json["ul_throughput"] as? NSNumber)?.doubleValue ?? 0
                let rtt = (json["base_rtt"] as? NSNumber)?.doubleValue
                let rpm = (json["responsiveness"] as? NSNumber)?.intValue
                    ?? (json["dl_responsiveness"] as? NSNumber)?.intValue
                let iface = (json["interface_name"] as? String) ?? "—"

                if dlBits <= 0 && ulBits <= 0 {
                    return .failure(NSError(domain: "SpeedTest", code: -1,
                                            userInfo: [NSLocalizedDescriptionKey: "Ölçüm verisi alınamadı."]))
                }

                return .success(SpeedTestResult(
                    downloadMbps: dlBits / 1_000_000.0,
                    uploadMbps: ulBits / 1_000_000.0,
                    idlePingMs: rtt,
                    rpm: rpm,
                    interfaceName: iface,
                    timestamp: Date()
                ))
            }.value

            self.speedTesting = false
            self.speedTestStatus = ""
            switch outcome {
            case .success(let r):
                self.lastSpeedTest = r
                self.endTask("✓ Hız testi tamamlandı")
            case .failure(let e):
                self.speedTestError = e.localizedDescription
                self.endTask()
            }
        }
    }

    // MARK: - Süpürgeç Öz Kaynak Ölçümü

    private func readSelfResources() {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let r = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if r == KERN_SUCCESS {
            selfMemoryBytes = Int64(vmInfo.phys_footprint)
        }

        var ri = rusage_info_v4()
        let pid = ProcessInfo.processInfo.processIdentifier
        let rr = withUnsafeMutablePointer(to: &ri) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }

        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let userSec = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
        let sysSec = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
        let totalCPUSec = userSec + sysSec

        var totalDiskIO: UInt64 = selfDiskReadBytes + selfDiskWriteBytes
        if rr == 0 {
            selfDiskReadBytes = ri.ri_diskio_bytesread
            selfDiskWriteBytes = ri.ri_diskio_byteswritten
            totalDiskIO = ri.ri_diskio_bytesread + ri.ri_diskio_byteswritten
        }

        let now = Date()
        if let prev = prevSelfUsage {
            let dt = now.timeIntervalSince(prev.at)
            if dt > 0.1 {
                let dCPU = max(0, totalCPUSec - prev.cpuSec)
                let cores = Double(max(1, coreCount))
                selfCPUPercent = min(100, (dCPU / (dt * cores)) * 100.0)
                let dIO = totalDiskIO >= prev.diskIO ? Double(totalDiskIO - prev.diskIO) : 0
                selfDiskSpeedBps = dIO / dt
            }
        }
        prevSelfUsage = (totalCPUSec, totalDiskIO, now)
    }

    // MARK: - Sistem Okumaları

    private func sampleCPUTicks() -> (totalUsed: Double, user: Double, system: Double, idle: Double) {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(DarwinHost.port, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return latestCPU }
        let t = load.cpu_ticks
        let now = (user: UInt32(t.0), system: UInt32(t.1), idle: UInt32(t.2), nice: UInt32(t.3))
        defer { prevTicks = now }
        guard let p = prevTicks else { return (0, 0, 0, 1) }
        // UInt32 sayaç taşmasına (wrap-around) dayanıklı çıkarma (&-)
        let u = Double(now.user &- p.user) + Double(now.nice &- p.nice)
        let s = Double(now.system &- p.system)
        let id = Double(now.idle &- p.idle)
        let total = u + s + id
        guard total > 0 else { return (0, 0, 0, 1) }
        return (
            totalUsed: min(max((u + s) / total, 0), 1),
            user: min(max(u / total, 0), 1),
            system: min(max(s / total, 0), 1),
            idle: min(max(id / total, 0), 1)
        )
    }

    private func samplePerCoreLoads() {
        var numCPUsU: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0
        let kr = host_processor_info(
            DarwinHost.port,
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUsU,
            &cpuInfo,
            &numCpuInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return }
        defer {
            let size = vm_size_t(Int(numCpuInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        let count = Int(numCPUsU)
        var current: [(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)] = []
        current.reserveCapacity(count)
        var loads: [Double] = []
        loads.reserveCapacity(count)

        for i in 0..<count {
            let base = Int(CPU_STATE_MAX) * i
            let u = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])
            let n = UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            let s = UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])
            let id = UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])
            current.append((u, s, id, n))

            if prevCoreTicks.count == count {
                let p = prevCoreTicks[i]
                let du = Double(u &- p.user) + Double(n &- p.nice)
                let ds = Double(s &- p.system)
                let did = Double(id &- p.idle)
                let tot = du + ds + did
                loads.append(tot > 0 ? min(max((du + ds) / tot, 0), 1) : 0)
            } else {
                loads.append(cpu)
            }
        }
        prevCoreTicks = current
        coreLoads = loads
    }

    private func readMemory(detailed: Bool = true) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(DarwinHost.port, HOST_VM_INFO64, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return }
        let page = Double(vm_kernel_page_size)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeablePages = UInt64(stats.purgeable_count)
        // XNU internal_page_count zaten purgeable_count içerir; Etkinlik Monitörü App Memory = internal - purgeable
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0

        let app = Double(appPages) * page
        let wired = Double(stats.wire_count) * page
        let compressed = Double(stats.compressor_page_count) * page

        let used = max(0, app + wired + compressed)
        if memoryUsed != used { memoryUsed = used }
        guard detailed else { return }
        let purgeable = Double(purgeablePages) * page
        let external = Double(stats.external_page_count) * page
        let freePages = stats.free_count - min(stats.free_count, stats.speculative_count)
        memApp = app
        memWired = wired
        memCompressed = compressed
        memCached = purgeable + external
        memFree = Double(freePages) * page
        pageIns = stats.pageins
        pageOuts = stats.pageouts
    }

    private func readSwap() {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            swapUsed = Double(swap.xsu_used)
            swapTotal = Double(swap.xsu_total)
        }
    }

    private func readDisk() {
        let url = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeNameKey,
            .volumeLocalizedFormatDescriptionKey
        ]
        if let v = try? url.resourceValues(forKeys: keys),
           let total = v.volumeTotalCapacity {
            let availImportant = Double(v.volumeAvailableCapacityForImportantUsage ?? 0)
            let availImmediate = Double(v.volumeAvailableCapacity ?? Int(availImportant))
            diskTotal = Double(total)
            diskFreeImmediate = max(0, availImmediate)
            diskPurgeable = max(0, availImportant - availImmediate)
            diskUsed = max(0, Double(total) - availImportant)
            if let name = v.volumeName, !name.isEmpty { volumeName = name }
            if let fmt = v.volumeLocalizedFormatDescription, !fmt.isEmpty { fileSystemFormat = fmt }
        }
    }

    /// Köprü, AirDrop/AWDL, Low-Latency WLAN, tünel ve sanal arayüzleri dışlayıp yalnızca fiziksel ağ arayüzlerini kabul eder.
    private func observeNetworkChanges() {
        guard let store = SCDynamicStoreCreate(nil, "com.eso.supurgec.network" as CFString, { _, _, _ in
            Task { @MainActor in SystemMonitor.shared.networkChanged() }
        }, nil) else { return }
        let patterns = ["State:/Network/Global/.*", "State:/Network/Interface/.*/(IPv4|IPv6|Link)",
                        "State:/Network/Service/.*/(IPv4|IPv6|DNS|PPP|IPSec)"]
        guard SCDynamicStoreSetNotificationKeys(store, nil, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(store, .main) else { return }
        netDynamicStore = store
    }

    private func networkChanged() {
        pendingNetworkChange?.cancel()
        pendingNetworkChange = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !stopping else { return }
            refreshNetworkInterfaces()
            networkRevision &+= 1
        }
    }

    private static func isPhysicalNetworkInterface(_ name: String) -> Bool {
        let excludedPrefixes = [
            "lo", "utun", "ppp", "ipsec", "bridge", "awdl", "llw", "ap",
            "anpi", "gif", "stf", "XHC", "vmenet", "vmnet", "feth", "tap", "tun", "pktap"
        ]
        if excludedPrefixes.contains(where: { name.hasPrefix($0) }) {
            return false
        }
        return name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    private func queryPrimarySystemInterface() -> String? {
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let dict = SCDynamicStoreCopyValue(netDynamicStore, key as CFString) as? [String: Any],
               let primary = dict["PrimaryInterface"] as? String,
               !primary.isEmpty {
                return primary
            }
        }
        return nil
    }

    /// `sysctl` + `NET_RT_IFLIST2` (`if_msghdr2` / `if_data64`) üzerinden 64-bit bayt sayaçlarını okur (4 GiB taşması yapmaz).
    private static func readPhysicalInterfaceCounters64() -> [String: NetworkSession.Counters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var needed: Int = 0
        guard sysctl(&mib, 6, nil, &needed, nil, 0) == 0, needed > 0 else { return nil }

        var buf = [UInt8](repeating: 0, count: needed + 2048)
        var actualLen = buf.count
        if sysctl(&mib, 6, &buf, &actualLen, nil, 0) != 0 {
            guard errno == ENOMEM else { return nil }
            needed = 0
            guard sysctl(&mib, 6, nil, &needed, nil, 0) == 0, needed > 0 else { return nil }
            buf = [UInt8](repeating: 0, count: needed + 4096)
            actualLen = buf.count
            guard sysctl(&mib, 6, &buf, &actualLen, nil, 0) == 0 else { return nil }
        }
        guard actualLen > 0 else { return nil }

        var result: [String: NetworkSession.Counters] = [:]
        let requiredUpFlags = Int32(IFF_UP | IFF_RUNNING)

        buf.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= actualLen {
                var hdr = if_msghdr()
                memcpy(&hdr, base.advanced(by: offset), MemoryLayout<if_msghdr>.size)
                let msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= actualLen else { break }
                defer { offset += msgLen }

                guard hdr.ifm_type == UInt8(RTM_IFINFO2),
                      msgLen >= MemoryLayout<if_msghdr2>.size else { continue }

                var hdr2 = if_msghdr2()
                memcpy(&hdr2, base.advanced(by: offset), MemoryLayout<if_msghdr2>.size)

                let flags = hdr2.ifm_flags
                guard (flags & requiredUpFlags) == requiredUpFlags,
                      (flags & Int32(IFF_LOOPBACK)) == 0 else { continue }

                var ifName: String? = nil
                let sdlOffset = offset + MemoryLayout<if_msghdr2>.stride
                if sdlOffset + MemoryLayout<sockaddr_dl>.size <= offset + msgLen {
                    var sdl = sockaddr_dl()
                    memcpy(&sdl, base.advanced(by: sdlOffset), MemoryLayout<sockaddr_dl>.size)
                    if sdl.sdl_family == UInt8(AF_LINK), sdl.sdl_nlen > 0,
                       let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) {
                        let nameStart = sdlOffset + dataOffset
                        let nameLen = Int(sdl.sdl_nlen)
                        if nameStart + nameLen <= offset + msgLen {
                            let slice = UnsafeRawBufferPointer(start: base.advanced(by: nameStart), count: nameLen)
                            ifName = String(decoding: slice, as: UTF8.self)
                        }
                    }
                }
                if ifName == nil && hdr2.ifm_index > 0 {
                    var cName = [CChar](repeating: 0, count: Int(IFNAMSIZ) + 1)
                    if if_indextoname(UInt32(hdr2.ifm_index), &cName) != nil {
                        ifName = String(cString: cName)
                    }
                }

                guard let name = ifName, Self.isPhysicalNetworkInterface(name) else { continue }
                result[name] = .init(index: hdr2.ifm_index, inB: hdr2.ifm_data.ifi_ibytes,
                                     outB: hdr2.ifm_data.ifi_obytes)
            }
        }
        return result
    }

    private func refreshNetworkInterfaces() {
        // 1. IP adreslerini ve aktif VPN tüneli durumunu getifaddrs ile tespit et (VPN baytları toplama katılmaz)
        var ipByInterface: [String: String] = [:]
        var tunnels = Set<String>()
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(first) }
            let upRunning = UInt32(IFF_UP | IFF_RUNNING)
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let p = ptr {
                let ifa = p.pointee
                ptr = ifa.ifa_next
                guard ifa.ifa_flags & upRunning == upRunning, ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                      let addr = ifa.ifa_addr else { continue }
                let family = Int32(addr.pointee.sa_family)
                guard family == AF_INET || family == AF_INET6 else { continue }
                let name = String(cString: ifa.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                                  nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let ip = String(cString: host).lowercased()
                // macOS boş utun aygıtlarına da bağlantı-yerel IPv6 adresi atar.
                guard !ip.hasPrefix("169.254."), !ip.hasPrefix("127."), ip != "0.0.0.0",
                      !ip.hasPrefix("fe80:"), ip != "::1", ip != "::" else { continue }
                if Self.isPhysicalNetworkInterface(name) {
                    if family == AF_INET || ipByInterface[name] == nil { ipByInterface[name] = ip }
                } else if ["utun", "ppp", "ipsec", "tun"].contains(where: name.hasPrefix) {
                    tunnels.insert(name)
                }
            }
        }
        activeVPNInterfaces = tunnels.sorted()
        interfaceAddresses = ipByInterface
        primaryInterface = queryPrimarySystemInterface()
        let chosen = primaryInterface.flatMap { Self.isPhysicalNetworkInterface($0) ? $0 : nil }
            ?? ipByInterface.keys.min()
        activeInterface = chosen ?? "—"
        localIP = chosen.flatMap { ipByInterface[$0] } ?? "—"
    }

    private func readNetworkRates() {
        // Bildirim kaydı başarısızsa önbellekte eski bir arayüzle kalma.
        if netDynamicStore == nil { refreshNetworkInterfaces() }
        guard let counters = Self.readPhysicalInterfaceCounters64() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let measured: [String: NetworkSession.Counters]
        if let primary = primaryInterface, let value = counters[primary] {
            measured = [primary: value]
        } else {
            measured = counters.filter { interfaceAddresses[$0.key] != nil }
        }
        let rates = networkSession.sample(measured, at: now)
        if netIn != rates.down { netIn = rates.down }
        if netOut != rates.up { netOut = rates.up }
        if totalNetIn != networkSession.received { totalNetIn = networkSession.received }
        if totalNetOut != networkSession.sent { totalNetOut = networkSession.sent }
    }

    nonisolated private static func readSysctlString(_ key: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func readSysctlInt(_ key: String) -> Int {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(key, &val, &size, nil, 0) == 0 else { return 0 }
        return Int(val)
    }
}
