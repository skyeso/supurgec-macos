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

    var needsBackgroundMemoryOrNet: Bool {
        showRAM || showNetwork || showDisk || showTemperature
    }

    static let metricFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    struct Metric {
        let text: String
        let minWidth: CGFloat
    }

    func metrics(monitor: SystemMonitor, font: NSFont) -> [Metric] {
        var parts: [Metric] = []
        func append(_ text: String, minimum sample: String) {
            let width = (sample as NSString).size(withAttributes: [.font: font]).width
            parts.append(Metric(text: text, minWidth: width))
        }

        let multi = [showCPU, showRAM, showNetwork, showDisk, showTemperature].filter { $0 }.count > 1

        if showCPU {
            let label = (showLabels && multi) ? "CPU " : ""
            append("\(label)\(formatPercent(monitor.cpuPercentInt))", minimum: "\(label)%99")
        }

        if showTemperature {
            if let temp = monitor.cpuTemperature {
                let degrees = min(max(Int(temp.rounded()), 0), 118)
                append("\(degrees)°C", minimum: "99°C")
            } else {
                append("—°C", minimum: "99°C")
            }
        }

        if showRAM {
            let label = (showLabels && multi) ? "RAM " : (showLabels && !showCPU ? "RAM " : "")
            switch ramFormat {
            case .percent:
                let pct = Int((monitor.memoryRatio * 100).rounded())
                append("\(label)\(formatPercent(pct))", minimum: "\(label)%99")
            case .gigabytes:
                let gb = monitor.memoryUsed / (1024 * 1024 * 1024)
                append(String(format: "%@%.1fG", label, gb), minimum: "\(label)99.9G")
            }
        }

        if showNetwork {
            append(formatNetworkSpeed(monitor.netIn), minimum: "↓9.9M")
        }

        if showDisk {
            let freeGB = max(0, monitor.diskTotal - monitor.diskUsed) / 1_000_000_000
            append(String(format: "%.0fG", freeGB), minimum: "99G")
        }

        return parts
    }

    func attributedTitle(monitor: SystemMonitor, font: NSFont, hasIcon: Bool) -> NSAttributedString {
        let parts = metrics(monitor: monitor, font: font)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        // AppKit'in ikon aralığını 12 puntoda yaklaşık 4 puntoya tamamla.
        let prefix = hasIcon && !parts.isEmpty ? "\u{2006}" : ""
        let title = NSMutableAttributedString(string: prefix, attributes: attributes)
        let separator = NSAttributedString(string: "\u{2002}", attributes: attributes)
        for (index, part) in parts.enumerated() {
            if index > 0 { title.append(separator) }
            let value = NSAttributedString(string: part.text, attributes: attributes)
            title.append(value)
            // Eksik genişliği yalnızca son karakterin ardına ekle. Ok ve sayı bitişik kalır.
            let extra = part.minWidth - value.size().width
            if extra > 0 {
                title.addAttribute(.kern, value: extra, range: NSRange(location: title.length - 1, length: 1))
            }
        }
        return title
    }

    private func formatPercent(_ value: Int) -> String {
        "%\(min(max(value, 0), 100))"
    }

        private func formatNetworkSpeed(_ bytesPerSec: Double) -> String {
        let mbps = max(0, bytesPerSec) / (1024 * 1024)
        if mbps >= 1000.0 {
            return String(format: "↓%.1fG", min(mbps / 1024.0, 99.9))
        } else if mbps >= 9.95 {
            return String(format: "↓%.0fM", mbps)
        } else if mbps >= 0.1 {
            return String(format: "↓%.1fM", mbps)
        } else {
            let kbps = Int(min(max(0, (bytesPerSec / 1024).rounded()), 999))
            return "↓\(kbps)K"
        }
    }

}
