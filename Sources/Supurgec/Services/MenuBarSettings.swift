import Foundation
import AppKit

enum MenuBarIconChoice: String, CaseIterable, Identifiable {
    case none = "none"
    case broom = "paintbrush.pointed.fill"
    case sparkles = "sparkles"
    case cpu = "cpu"
    case memory = "memorychip"
    case gauge = "gauge.with.dots.needle.67percent"
    case bolt = "bolt.fill"
    case leaf = "leaf.fill"
    case shield = "shield.lefthalf.filled"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "İkon Yok (Sadece Yazı)"
        case .broom: return "Fırça / Süpürge"
        case .sparkles: return "Parıltı"
        case .cpu: return "İşlemci"
        case .memory: return "Bellek Çipi"
        case .gauge: return "Gösterge"
        case .bolt: return "Şimşek"
        case .leaf: return "Yaprak"
        case .shield: return "Kalkan"
        }
    }

    var symbolName: String? {
        self == .none ? nil : rawValue
    }
}

enum RAMDisplayFormat: String, CaseIterable, Identifiable {
    case percent = "percent"
    case gigabytes = "gb"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .percent: return "Yüzde (%65)"
        case .gigabytes: return "Gigabayt (10,4 GB)"
        }
    }
}

@MainActor
final class MenuBarSettings: ObservableObject {
    static let shared = MenuBarSettings()

    private let defaults = UserDefaults.standard

    @Published var customLayout: Bool {
        didSet { defaults.set(customLayout, forKey: "mb.customLayout") }
    }
    @Published var iconChoice: MenuBarIconChoice {
        didSet { defaults.set(iconChoice.rawValue, forKey: "mb.iconChoice") }
    }
    @Published var showCPU: Bool {
        didSet {
            if !showCPU && !showRAM && !showNetwork && !showDisk && !showTemperature && iconChoice == .none {
                iconChoice = .broom
            }
            defaults.set(showCPU, forKey: "mb.showCPU")
        }
    }
    @Published var showRAM: Bool {
        didSet {
            if !showCPU && !showRAM && !showNetwork && !showDisk && !showTemperature && iconChoice == .none {
                iconChoice = .broom
            }
            defaults.set(showRAM, forKey: "mb.showRAM")
        }
    }
    @Published var ramFormat: RAMDisplayFormat {
        didSet { defaults.set(ramFormat.rawValue, forKey: "mb.ramFormat") }
    }
    @Published var showNetwork: Bool {
        didSet {
            if !showCPU && !showRAM && !showNetwork && !showDisk && !showTemperature && iconChoice == .none {
                iconChoice = .broom
            }
            defaults.set(showNetwork, forKey: "mb.showNetwork")
        }
    }
    @Published var showDisk: Bool {
        didSet {
            if !showCPU && !showRAM && !showNetwork && !showDisk && !showTemperature && iconChoice == .none {
                iconChoice = .broom
            }
            defaults.set(showDisk, forKey: "mb.showDisk")
        }
    }
    @Published var showTemperature: Bool {
        didSet {
            if !showCPU && !showRAM && !showNetwork && !showDisk && !showTemperature && iconChoice == .none {
                iconChoice = .broom
            }
            defaults.set(showTemperature, forKey: "mb.showTemperature")
        }
    }
    @Published var showLabels: Bool {
        didSet { defaults.set(showLabels, forKey: "mb.showLabels") }
    }
    @Published var refreshInterval: Double {
        didSet {
            defaults.set(refreshInterval, forKey: "mb.refreshInterval")
            SystemMonitor.shared.applyRefreshIntervalChange()
        }
    }

    private init() {
        self.customLayout = defaults.bool(forKey: "mb.customLayout")
        let savedIcon = defaults.string(forKey: "mb.iconChoice") ?? MenuBarIconChoice.none.rawValue
        self.iconChoice = MenuBarIconChoice(rawValue: savedIcon) ?? .none
        self.showCPU = defaults.object(forKey: "mb.showCPU") as? Bool ?? true
        self.showRAM = defaults.object(forKey: "mb.showRAM") as? Bool ?? false
        let savedRAMFmt = defaults.string(forKey: "mb.ramFormat") ?? RAMDisplayFormat.percent.rawValue
        self.ramFormat = RAMDisplayFormat(rawValue: savedRAMFmt) ?? .percent
        self.showNetwork = defaults.object(forKey: "mb.showNetwork") as? Bool ?? false
        self.showDisk = defaults.object(forKey: "mb.showDisk") as? Bool ?? false
        self.showTemperature = defaults.object(forKey: "mb.showTemperature") as? Bool ?? false
        self.showLabels = defaults.object(forKey: "mb.showLabels") as? Bool ?? true
        let savedInterval = defaults.double(forKey: "mb.refreshInterval")
        self.refreshInterval = savedInterval > 0 ? savedInterval : 2.0
    }

    struct Selection {
        var showCPU = true
        var showRAM = true
        var showNetwork = true
        var showTemperature = false
        var showDisk = false

        var hasMetrics: Bool {
            showCPU || showRAM || showNetwork || showDisk || showTemperature
        }
    }

    // İzleyici ve çizim aynı verileri kullanır. Özel tercihler standart düzenden bağımsızdır.
    var selection: Selection {
        guard customLayout else { return Selection() }
        return Selection(showCPU: showCPU, showRAM: showRAM, showNetwork: showNetwork,
                         showTemperature: showTemperature, showDisk: showDisk)
    }

    func content(monitor: SystemMonitor) -> MenuBarContent {
        let visible = selection
        var parts: [MenuBarContent.Metric] = []
        if visible.showCPU {
            parts.append(.cpu(formatPercent(monitor.cpuPercentInt)))
        }
        if visible.showTemperature {
            let degrees = monitor.cpuTemperature.map { String(min(max(Int($0.rounded()), 0), 118)) }
            parts.append(.temperature((degrees ?? "—") + "°C"))
        }
        if visible.showRAM {
            if customLayout && ramFormat == .percent {
                parts.append(.ram(formatPercent(Int((monitor.memoryRatio * 100).rounded()))))
            } else {
                let gb = monitor.memoryUsed / (1024 * 1024 * 1024)
                parts.append(.ram(String(format: "%.1fG", gb)))
            }
        }
        if visible.showNetwork {
            parts.append(.rates(upload: monitor.netOut, download: monitor.netIn))
        }
        if visible.showDisk {
            let freeGB = max(0, monitor.diskTotal - monitor.diskUsed) / 1_000_000_000
            parts.append(.disk(String(format: "%.0fG", freeGB)))
        }

        return MenuBarContent(symbol: customLayout ? iconChoice.symbolName : nil, metrics: parts,
                              showLabels: !customLayout || showLabels)
    }

    private func formatPercent(_ value: Int) -> String {
        "%\(min(max(value, 0), 100))"
    }
}
