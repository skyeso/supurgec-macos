import SwiftUI

struct MainWindowView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewState private var selectedModule: NavModule = .smartScan
    @ViewState private var hoveredModule: NavModule? = nil
    @ViewState private var selfCardHovered = false

    @StateObject private var junkScanner: JunkScanner
    @StateObject private var uninstaller = UninstallerModel()
    @StateObject private var optimization: OptimizationModel
    @StateObject private var maintenance: MaintenanceModel
    @StateObject private var smartScan: SmartScanModel
    @StateObject private var resourceInspector = ResourceInspectorModel()
    @ObservedObject private var monitor = SystemMonitor.shared

    init() {
        let junk = JunkScanner()
        let opt = OptimizationModel()
        let maint = MaintenanceModel()
        _junkScanner = StateObject(wrappedValue: junk)
        _optimization = StateObject(wrappedValue: opt)
        _maintenance = StateObject(wrappedValue: maint)
        _smartScan = StateObject(wrappedValue: SmartScanModel(junkScanner: junk, optimization: opt, maintenance: maint))
    }

    private let sections = ["Genel", "Canlı İzleyici", "Temizlik", "Hız", "Uygulamalar", "Tercihler"]

    /// Yalnızca DSH etiketli test paketinde görünen ayırt edici rozet.
    private var isDSHBuild: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "SupurgecBuildChannel") as? String) == "DSH"
    }

    var body: some View {
        ZStack {
            if reduceTransparency {
                Theme.windowBg
                    .ignoresSafeArea()
            } else {
                WindowVisualEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
                    .ignoresSafeArea()
                Theme.windowBg.opacity(0.90)
                    .ignoresSafeArea()
            }

            HStack(spacing: 0) {
                sidebar
                Rectangle()
                    .fill(Theme.sidebarDivider)
                    .frame(width: 1)
                detailContent
                    .padding(.top, 26)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(minWidth: 1020, minHeight: 680)
        .preferredColorScheme(.dark)
        .onAppear {
            monitor.beginInteractiveSession()
        }
        .onDisappear {
            monitor.endInteractiveSession()
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToModule)) { note in
            if let target = note.object as? NavModule {
                withAnimation(.easeOut(duration: 0.2)) { selectedModule = target }
            }
        }
    }

    // MARK: - Sol Kenar Çubuğu

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AppBrandLogo(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text("Süpürgeç")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.primaryText)
                        if isDSHBuild {
                            Text("DSH TEST")
                                .font(.system(size: 8.5, weight: .black, design: .rounded))
                                .foregroundStyle(Theme.skyBlue)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Theme.selectedFill))
                                .overlay(Capsule().strokeBorder(Theme.selectedStroke, lineWidth: 1))
                        }
                    }
                    Text("Mac Bakım Stüdyosu")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.subtleText)
                }
                Spacer()
            }
            .padding(.top, 42)
            .padding(.horizontal, 18)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(sections, id: \.self) { sec in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(sec.uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .tracking(1.1)
                                .foregroundStyle(Theme.faintText)
                                .padding(.horizontal, 12)

                            ForEach(NavModule.allCases.filter { $0.section == sec }) { mod in
                                sidebarRow(mod)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }

            // Sol Alt: Sabit Genişlikli Süpürgeç Öz Kaynak İzleyici + Disk Özeti (Kayma Yapmaz!)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(monitor.isBusyTaskRunning ? Theme.iconPrimary : Theme.successGreen)
                            .frame(width: 6, height: 6)
                        Text(monitor.currentActivity)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }

                    // 3 Sabit Sütun: Tek haneden çift haneye çıkınca satır ASLA kaymaz veya alt satıra düşmez
                    HStack(spacing: 0) {
                        Text(String(format: "CPU %%%.1f", monitor.selfCPUPercent))
                            .frame(width: 72, alignment: .leading)
                        Text(String(format: "RAM %.0f MB", Double(monitor.selfMemoryBytes) / (1024 * 1024)))
                            .frame(width: 82, alignment: .center)
                        Text(monitor.selfGPUActive ? "GPU Aktif" : "GPU %0")
                            .frame(width: 58, alignment: .trailing)
                    }
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.subtleText)
                    .monospacedDigit()
                    .lineLimit(1)
                }

                Divider().overlay(Theme.cardStroke)

                HStack(spacing: 6) {
                    SemanticIconBadge(symbol: "internaldrive.fill", tint: Theme.skyBlue, boxSize: 20, iconSize: 10, cornerRadius: 5)
                    Text("SSD:")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                    Spacer()
                    Text("\((monitor.diskTotal - monitor.diskUsed).formattedBytes) boş")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.subtleText)
                        .lineLimit(1)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.skyBlue.opacity(0.12))
                        Capsule()
                            .fill(Theme.skyBlue)
                            .frame(width: max(6, geo.size.width * monitor.diskRatio))
                    }
                }
                .frame(height: 4)
            }
            .padding(12)
            .background(ProCardSurface(cornerRadius: 12, isHovered: selfCardHovered))
            .contentShape(Rectangle())
            .onHover { h in
                withAnimation(.easeOut(duration: 0.14)) { selfCardHovered = h }
            }
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.2)) { selectedModule = .settings }
            }
            .help("Süpürgeç'in tüm kaynak detaylarını görmek için tıklayın")
            .padding(.horizontal, 12)
            .padding(.top, 8)

            // En Alt Sürüm ve Katkı İmzası
            VStack(spacing: 2) {
                Text("Alpha Sürüm 0.6.1")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.subtleText)
                Text("Ensar Gemici katkılarıyla")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.faintText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .frame(width: 258)
        .background(reduceTransparency ? Theme.sidebarSolid : Theme.sidebarSolid.opacity(0.95))
    }

    private func sidebarRow(_ mod: NavModule) -> some View {
        let active = selectedModule == mod
        let hovered = hoveredModule == mod
        return Button {
            withAnimation(.easeOut(duration: 0.2)) {
                selectedModule = mod
            }
        } label: {
            HStack(spacing: 10) {
                SemanticIconBadge(
                    symbol: mod.icon,
                    tint: active ? Theme.skyBlue : mod.semanticTint,
                    boxSize: 23,
                    iconSize: 12,
                    cornerRadius: 6
                )

                Text(mod.title)
                    .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.white : Theme.primaryText.opacity(0.86))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if mod == .systemJunk && junkScanner.phase == .results && junkScanner.selectedSize > 0 {
                    Text(junkScanner.selectedSize.formattedBytes)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.dangerRed)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.dangerRed.opacity(0.14)))
                        .overlay(Capsule().strokeBorder(Theme.dangerRed.opacity(0.38), lineWidth: 1))
                } else if mod == .memoryMonitor {
                    Text(String(format: "%%%.0f", monitor.memoryRatio * 100))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(active ? Color.white : Theme.subtleText)
                        .monospacedDigit()
                } else if mod == .cpuMonitor {
                    Text("%\(monitor.cpuPercentInt)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(active ? Color.white : Theme.subtleText)
                        .monospacedDigit()
                } else if mod == .fanMonitor {
                    Text(String(format: "%.0f°C", monitor.cpuTemperature))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(active ? Color.white : Theme.subtleText)
                        .monospacedDigit()
                } else if mod == .diskMonitor {
                    Text("\((monitor.diskTotal - monitor.diskUsed).formattedBytes)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(active ? Color.white : Theme.subtleText)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(active ? Theme.selectedFill : (hovered ? Theme.cardHoverFill.opacity(0.75) : .clear))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(active ? Theme.selectedStroke : .clear, lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            hoveredModule = h ? mod : (hoveredModule == mod ? nil : hoveredModule)
        }
    }

    // MARK: - Sağ İçerik Alanı

    @ViewBuilder
    private var detailContent: some View {
        let nav: (NavModule) -> Void = { target in
            withAnimation(.easeOut(duration: 0.2)) { selectedModule = target }
        }
        switch selectedModule {
        case .smartScan:
            SmartScanView(model: smartScan, onNavigate: nav)
        case .memoryMonitor:
            MemoryMonitorDetailView(inspector: resourceInspector, onNavigate: nav)
        case .cpuMonitor:
            CPUMonitorDetailView(inspector: resourceInspector, onNavigate: nav)
        case .fanMonitor:
            FanControlView(onNavigate: nav)
        case .diskMonitor:
            DiskMonitorDetailView(inspector: resourceInspector, onNavigate: nav)
        case .networkMonitor:
            NetworkMonitorDetailView(inspector: resourceInspector, onNavigate: nav)
        case .systemJunk:
            SystemJunkView(scanner: junkScanner)
        case .uninstaller:
            UninstallerView(model: uninstaller)
        case .optimization:
            OptimizationView(model: optimization)
        case .maintenance:
            MaintenanceView(model: maintenance)
        case .settings:
            SettingsView()
        }
    }
}
