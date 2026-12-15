import SwiftUI

/// macOS CommandLineTools ortamında SwiftUIMacros eklentisi olmadan da
/// SwiftUI.State propertyWrapper'ını doğrudan kullanmak için tür takma adı.
typealias ViewState<Value> = SwiftUI.State<Value>

extension Notification.Name {
    static let navigateToModule = Notification.Name("SupurgecNavigateToModule")
}

enum NavModule: String, CaseIterable, Identifiable {
    case smartScan
    case memoryMonitor
    case cpuMonitor
    case fanMonitor
    case diskMonitor
    case networkMonitor
    case systemJunk
    case uninstaller
    case optimization
    case maintenance
    case settings

    var id: String { rawValue }

    var isLiveMonitor: Bool {
        switch self {
        case .memoryMonitor, .cpuMonitor, .fanMonitor, .diskMonitor, .networkMonitor:
            return true
        default:
            return false
        }
    }

    var section: String {
        switch self {
        case .smartScan: return "Genel"
        case .memoryMonitor, .cpuMonitor, .fanMonitor, .diskMonitor, .networkMonitor: return "Canlı İzleyici"
        case .systemJunk: return "Temizlik"
        case .optimization, .maintenance: return "Hız"
        case .uninstaller: return "Uygulamalar"
        case .settings: return "Tercihler"
        }
    }

    var title: String {
        switch self {
        case .smartScan: return "Akıllı Tarama"
        case .memoryMonitor: return "Bellek"
        case .cpuMonitor: return "İşlemci"
        case .fanMonitor: return "Fan ve Sıcaklık"
        case .diskMonitor: return "Disk"
        case .networkMonitor: return "Ağ"
        case .systemJunk: return "Sistem Çöpü"
        case .uninstaller: return "Kaldırıcı"
        case .optimization: return "Optimizasyon"
        case .maintenance: return "Bakım"
        case .settings: return "Ayarlar"
        }
    }

    /// Üst izleyici sekmelerinde yer kazanmak için kısa etiket.
    var shortTitle: String {
        if self == .fanMonitor { return "Fan" }
        return title
    }

    var subtitle: String {
        switch self {
        case .smartScan:
            return "Mac'inizi tek dokunuşla analiz edin: gereksiz dosyaları temizleyin, başlangıç öğelerini denetleyin ve performansı artırın."
        case .memoryMonitor:
            return "Belleğinizi kullanan tüm uygulamaları, alt süreçlerini, bağlı/sıkıştırılmış RAM dağılımını ve takas (swap) sağlığını tüm detaylarıyla inceleyin."
        case .cpuMonitor:
            return "Çekirdek bazlı anlık işlemci yükünü, sistem/kullanıcı dağılımını ve işlemciyi kullanan tüm uygulamaları canlı olarak takip edin."
        case .fanMonitor:
            return "CPU, GPU, SSD ve batarya termal sensörlerini canlı izleyin; Macs Fan Control gibi fan hızını istediğiniz RPM değerine ayarlayın."
        case .diskMonitor:
            return "APFS depolama dağılımını, temizlenebilir sistem önbelleğini, klasör bazlı alan kullanımını ve unutulmuş büyük dosyaları keşfedin."
        case .networkMonitor:
            return "Hangi uygulamanın anlık ne kadar veri indirip yüklediğini, ağ geçidi/DNS detaylarını ve bağlantı kalitenizi canlı izleyin."
        case .systemJunk:
            return "Önbellekleri, günlükleri, Xcode ve geliştirici kalıntılarını temizleyerek diskinizde güvenli şekilde yer açın."
        case .uninstaller:
            return "İstemediğiniz uygulamaları arkalarında bıraktıkları tüm gizli destek ve önbellek dosyalarıyla birlikte kaldırın."
        case .optimization:
            return "Mac'inizin açılışında başlayan servisleri anlaşılır açıklamalarla yönetin ve kaynak tüketen uygulamaları denetleyin."
        case .maintenance:
            return "RAM boşaltma, DNS önbelleği sıfırlama ve Spotlight indeksleme gibi bakım betikleriyle sisteminizi tazeleyin."
        case .settings:
            return "Üst menü çubuğu görünümünü kişiselleştirin, izinleri yönetin ve Süpürgeç'in kendi anlık kaynak tüketimini izleyin."
        }
    }

    var icon: String {
        switch self {
        case .smartScan: return "paintbrush.pointed.fill"
        case .memoryMonitor: return "memorychip"
        case .cpuMonitor: return "cpu.fill"
        case .fanMonitor: return "fanblades.fill"
        case .diskMonitor: return "internaldrive.fill"
        case .networkMonitor: return "network"
        case .systemJunk: return "trash.circle.fill"
        case .uninstaller: return "xmark.app.fill"
        case .optimization: return "gauge.with.dots.needle.67percent"
        case .maintenance: return "wrench.and.screwdriver.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var heroSymbol: String {
        switch self {
        case .smartScan: return "paintbrush.pointed.fill"
        case .memoryMonitor: return "memorychip.fill"
        case .cpuMonitor: return "cpu.fill"
        case .fanMonitor: return "fanblades.fill"
        case .diskMonitor: return "internaldrive.fill"
        case .networkMonitor: return "waveform.path.ecg"
        case .systemJunk: return "externaldrive.fill.badge.minus"
        case .uninstaller: return "square.stack.3d.up.slash.fill"
        case .optimization: return "bolt.shield.fill"
        case .maintenance: return "gearshape.2.fill"
        case .settings: return "slider.horizontal.3"
        }
    }

    var semanticTint: Color {
        switch self {
        case .memoryMonitor, .optimization:
            return Theme.successGreen
        case .cpuMonitor, .diskMonitor, .networkMonitor, .smartScan, .maintenance, .settings:
            return Theme.skyBlue
        case .fanMonitor:
            return Theme.warningAmber
        case .systemJunk, .uninstaller:
            return Theme.dangerRed
        }
    }

    var accentColors: [Color] {
        [semanticTint, Theme.skyBlue, Theme.accentBlue]
    }

    var primaryAccent: Color { semanticTint }

    var backdropColors: [Color] {
        [Theme.windowBg, Theme.windowBg, Theme.windowBg]
    }
}

extension ThermalSensorCategory {
    var semanticTint: Color {
        switch self {
        case .cpu: return Theme.skyBlue
        case .gpu: return Theme.warningAmber
        case .memory: return Theme.successGreen
        case .storage: return Theme.skyBlue
        case .battery: return Theme.successGreen
        }
    }
}

enum Theme {
    // Raycast / macOS Pro Dengeli Koyu Palet
    static let windowBg = Color(red: 18 / 255, green: 18 / 255, blue: 21 / 255)           // #121215
    static let sidebarSolid = Color(red: 24 / 255, green: 24 / 255, blue: 28 / 255)       // #18181C
    static let sidebarDivider = Color.white.opacity(0.08)                                 // white %8
    static let cardSolid = Color(red: 29 / 255, green: 29 / 255, blue: 34 / 255)          // #1D1D22
    static let cardFill = Color(red: 29 / 255, green: 29 / 255, blue: 34 / 255).opacity(0.94)
    static let cardHoverFill = Color(red: 37 / 255, green: 37 / 255, blue: 44 / 255)      // #25252C
    static let cardHover = Color(red: 37 / 255, green: 37 / 255, blue: 44 / 255)          // #25252C
    static let cardStroke = Color.white.opacity(0.10)                                     // white %10
    static let cardRimGradient = LinearGradient(
        colors: [Color.white.opacity(0.17), Color.white.opacity(0.10), Color.white.opacity(0.08)],
        startPoint: .top,
        endPoint: .bottom
    )

    // Tek İmza Vurgu Rengi (#0A84FF / #38BDF8)
    static let accentBlue = Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255)       // #0A84FF
    static let accentBlueHover = Color(red: 28 / 255, green: 146 / 255, blue: 255 / 255)
    static let skyBlue = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)          // #38BDF8
    static let selectedFill = Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255).opacity(0.16)
    static let selectedStroke = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.45)

    // Nötr İkincil Buton Yüzeyleri
    static let neutralBtnFill = Color(red: 37 / 255, green: 37 / 255, blue: 44 / 255)     // #25252C
    static let neutralBtnStroke = Color.white.opacity(0.12)

    // Birincil Aksiyon Butonları (#0A84FF + Beyaz Yazı)
    static let primaryBtnBg = Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255)     // #0A84FF
    static let primaryBtnFg = Color.white

    // Tipografi & İkon Tonları
    static let iconPrimary = Color(red: 245 / 255, green: 245 / 255, blue: 247 / 255)     // #F5F5F7
    static let iconSecondary = Color(red: 152 / 255, green: 152 / 255, blue: 159 / 255)   // #98989F
    static let primaryText = Color(red: 245 / 255, green: 245 / 255, blue: 247 / 255)     // #F5F5F7
    static let subtleText = Color(red: 152 / 255, green: 152 / 255, blue: 159 / 255)      // #98989F
    static let faintText = Color(red: 152 / 255, green: 152 / 255, blue: 159 / 255).opacity(0.76)

    // Semantik Pro Metrik Renkleri
    static let successGreen = Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255)     // #34D399 Yumuşak zümrüt
    static let warningAmber = Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)     // #FBBF24 Sıcak kehribar
    static let dangerRed = Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255)       // #F87171 Yumuşak mercan
}
