import SwiftUI
import AppKit

struct MenuBarMonitorView: View {
    enum Page {
        case overview
        case memory
        case cpu
        case network
        case disk
    }

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject var monitor = SystemMonitor.shared
    var onOpenMainWindow: (NavModule?) -> Void

    @ViewState private var page: Page = .overview
    @ViewState private var trashState: TrashState = .loading
    @ViewState private var confirmingTrashEmpty = false
    @ViewState private var freeingRAM = false
    @ViewState private var emptyingTrash = false
    @ViewState private var trashErrorNotice: String? = nil
    @ViewState private var hoveredID: String? = nil

    private let cardBg = Theme.cardSolid
    private let stroke = Theme.cardStroke

    var body: some View {
        ZStack(alignment: .top) {
            if reduceTransparency {
                Theme.windowBg
            } else {
                WindowVisualEffectView(material: .popover, blendingMode: .behindWindow)
                Theme.windowBg.opacity(0.90)
            }

            Group {
                switch page {
                case .overview:
                    overviewContent
                case .memory:
                    memoryDetailView
                case .cpu:
                    cpuDetailView
                case .network:
                    networkDetailView
                case .disk:
                    diskDetailView
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 384, height: 506)
        .preferredColorScheme(.dark)
        .onAppear {
            refreshTrash()
        }
        .task(id: page) {
            if page == .cpu || page == .memory {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3.5))
                    guard !Task.isCancelled else { break }
                    monitor.refreshTopConsumers(manual: false)
                }
            } else if page == .network {
                monitor.refreshTopNetworkConsumers(manual: false)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3.5))
                    guard !Task.isCancelled else { break }
                    monitor.refreshTopNetworkConsumers(manual: false)
                }
            }
        }
    }

    // MARK: - Ana Özet Ekranı

    private var overviewContent: some View {
        VStack(spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    AppBrandLogo(size: 24)
                    Text("Süpürgeç Monitör")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.primaryText)
                }
                Spacer()
                Text(uptimeString)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.subtleText)

                Button {
                    onOpenMainWindow(.settings)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.iconPrimary)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(hoveredID == "settings" ? Theme.cardHoverFill : Theme.cardSolid)
                                .overlay(Circle().strokeBorder(Theme.cardRimGradient, lineWidth: 1))
                        )
                }
                .buttonStyle(.plain)
                .onHover { h in hoveredID = h ? "settings" : (hoveredID == "settings" ? nil : hoveredID) }
                .help("Üst Barı ve Ayarları Kişiselleştir")
            }

            HStack(spacing: 10) {
                diskTile
                memoryTile
            }

            HStack(spacing: 10) {
                cpuTile
                networkTile
            }

            // Canlı Sıcaklık ve Hızlı Fan Kontrol Satırı
            HStack(spacing: 8) {
                Button {
                    onOpenMainWindow(.fanMonitor)
                } label: {
                    HStack(spacing: 8) {
                        SemanticIconBadge(symbol: "fanblades.fill", tint: Theme.warningAmber, boxSize: 24, iconSize: 12, cornerRadius: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            let cpuText = monitor.cpuTemperature.map { String(format: "%.0f°C", $0) } ?? "—"
                            let gpuText = monitor.gpuTemperature.map { String(format: "%.0f°C", $0) } ?? "—"
                            Text("CPU \(cpuText) · GPU \(gpuText)")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.primaryText)
                                .monospacedDigit()
                            Text(monitor.fans.first.map {
                                $0.actualRPM > 50
                                    ? String(format: "%.0f RPM (%@)", $0.actualRPM, $0.isManualMode ? "Manuel" : "Otomatik")
                                    : ($0.isManualMode ? "0 RPM (Manuel)" : "Fan: 0 RPM (Sessiz)")
                            } ?? "Termal İzleyici")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.subtleText)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    ForEach([("Oto", FanControlPreset.auto), ("%50", .balanced), ("Maks", .turbo)], id: \.0) { label, preset in
                        let active = monitor.activeFanPreset == preset
                        Button {
                            monitor.applyFanPreset(preset)
                        } label: {
                            Text(label)
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(active ? Color.white : Theme.subtleText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule()
                                        .fill(active ? Theme.selectedFill : Color.white.opacity(0.05))
                                        .overlay(Capsule().strokeBorder(active ? Theme.selectedStroke : Color.clear, lineWidth: 1))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.isApplyingFanControl || (preset != .auto && monitor.manualFanControlBlocked))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(ProCardSurface(cornerRadius: 12, isHovered: hoveredID == "fan"))
            .onHover { h in hoveredID = h ? "fan" : (hoveredID == "fan" ? nil : hoveredID) }

            // Çöp Kutusu Satırı (Yanlışlıkla Basmaya Karşı Onaylı!)
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    SemanticIconBadge(symbol: trashIconName, tint: Theme.dangerRed, boxSize: 24, iconSize: 12, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Çöp Kutusu")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text(confirmingTrashEmpty ? "Öğeler kalıcı olarak silinecek!" : trashSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(confirmingTrashEmpty ? Theme.warningAmber : Theme.subtleText)
                            .lineLimit(1)
                    }
                    Spacer()
                    trashActionView
                }

                if confirmingTrashEmpty {
                    HStack(spacing: 8) {
                        Text("Emin misiniz?")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                        Spacer()
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { confirmingTrashEmpty = false }
                        } label: {
                            Text("Vazgeç")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.subtleText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.white.opacity(0.07)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            confirmingTrashEmpty = false
                            emptyTrash()
                        } label: {
                            Text("Evet, Kalıcı Boşalt")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Theme.dangerRed.opacity(0.88)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }

                if let err = trashErrorNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.warningAmber)
                        Text(err)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.warningAmber)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button {
                            trashErrorNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Theme.subtleText)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(10)
            .background(
                Group {
                    if confirmingTrashEmpty {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(cardBg)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.dangerRed.opacity(0.5), lineWidth: 1))
                    } else {
                        ProCardSurface(cornerRadius: 12, isHovered: hoveredID == "trash")
                    }
                }
            )
            .onHover { h in hoveredID = h ? "trash" : (hoveredID == "trash" ? nil : hoveredID) }

            // Süpürgeç Canlı Öz Tüketim Çubuğu
            HStack(spacing: 6) {
                Circle()
                    .fill(monitor.isBusyTaskRunning ? Theme.skyBlue : Theme.successGreen)
                    .frame(width: 6, height: 6)
                Text(monitor.currentActivity)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                Spacer()
                Text(String(format: "CPU %%%.1f · %@", monitor.selfCPUPercent, monitor.selfMemoryBytes.formattedMemory))
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Theme.subtleText)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)

            Spacer(minLength: 0)

            // Alt Eylem Çubuğu
            HStack(spacing: 10) {
                Button {
                    onOpenMainWindow(nil)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "macwindow")
                        Text("Süpürgeç'i Aç")
                    }
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.primaryBtnFg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        ProPrimaryFill(
                            shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                            isHovered: hoveredID == "openMain"
                        )
                    )
                }
                .buttonStyle(.plain)
                .onHover { h in hoveredID = h ? "openMain" : (hoveredID == "openMain" ? nil : hoveredID) }

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.subtleText)
                        .frame(width: 34, height: 34)
                        .background(ProCardSurface(cornerRadius: 10, isHovered: hoveredID == "quit"))
                }
                .buttonStyle(.plain)
                .onHover { h in hoveredID = h ? "quit" : (hoveredID == "quit" ? nil : hoveredID) }
                .help("Süpürgeç'ten Çık")
            }
        }
    }

    private var trashIconName: String {
        if case .items = trashState { return "trash.fill" }
        return "trash"
    }

    private var trashSubtitle: String {
        switch trashState {
        case .loading:
            return "Kontrol ediliyor…"
        case .empty:
            return "Boş"
        case .items(let count, let bytes, let partial):
            if partial { return "\(count) öğe · Kısmi erişim" }
            if bytes > 0 {
                return "\(count) öğe · \(bytes.formattedBytes)"
            }
            return "\(count) öğe dolu"
        case .permissionNeeded:
            return "Erişim kısıtlı · Tam Disk Erişimi'ni kontrol edin"
        }
    }

    @ViewBuilder
    private var trashActionView: some View {
        switch trashState {
        case .items:
            if emptyingTrash {
                ProgressView().controlSize(.mini)
            } else if !confirmingTrashEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { confirmingTrashEmpty = true }
                } label: {
                    Text("Boşalt")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.neutralBtnFill).overlay(Capsule().strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
                }
                .buttonStyle(.plain)
            }
        case .permissionNeeded:
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("İzin Ver")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Theme.neutralBtnFill).overlay(Capsule().strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
            }
            .buttonStyle(.plain)
        default:
            EmptyView()
        }
    }

    // MARK: - Tıklanabilir Kutucuklar

    private var diskTile: some View {
        let free = max(0, monitor.diskTotal - monitor.diskUsed)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SemanticIconBadge(symbol: "internaldrive.fill", tint: Theme.skyBlue, boxSize: 22, iconSize: 11, cornerRadius: 6)
                Text("Macintosh HD")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Theme.subtleText)
            }
            Text(free.formattedBytes)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.primaryText)
            Text("Kullanılabilir alan")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.subtleText)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.skyBlue.opacity(0.12))
                    Capsule()
                        .fill(Theme.skyBlue)
                        .frame(width: max(4, geo.size.width * monitor.diskRatio))
                }
            }
            .frame(height: 3.5)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ProCardSurface(cornerRadius: 12, isHovered: hoveredID == "disk"))
        .contentShape(Rectangle())
        .onHover { h in hoveredID = h ? "disk" : (hoveredID == "disk" ? nil : hoveredID) }
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.16)) { page = .disk }
        }
    }

    private var memoryTile: some View {
        let ratio = monitor.memoryRatio
        let tint: Color = monitor.memoryPressureTint
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SemanticIconBadge(symbol: "memorychip", tint: Theme.successGreen, boxSize: 22, iconSize: 11, cornerRadius: 6)
                Text("Bellek")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                Button {
                    freeRAM()
                } label: {
                    if freeingRAM {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("Boşalt")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Theme.neutralBtnFill).overlay(Capsule().strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
                    }
                }
                .buttonStyle(.plain)
                .disabled(freeingRAM)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%%%.0f", ratio * 100))
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                Text("Detay ›")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.subtleText)
            }
            Text("\(monitor.memoryUsed.formattedMemory) / \(monitor.memoryTotal.formattedMemory)")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.subtleText)
                .fixedSize(horizontal: false, vertical: true)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.12))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, geo.size.width * min(1, ratio)))
                }
            }
            .frame(height: 3.5)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ProCardSurface(cornerRadius: 12, isHovered: hoveredID == "mem"))
        .contentShape(Rectangle())
        .onHover { h in hoveredID = h ? "mem" : (hoveredID == "mem" ? nil : hoveredID) }
        .onTapGesture {
            monitor.refreshTopConsumers()
            withAnimation(.easeOut(duration: 0.16)) { page = .memory }
        }
    }

    private var cpuTile: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SemanticIconBadge(symbol: "cpu.fill", tint: Theme.skyBlue, boxSize: 22, iconSize: 11, cornerRadius: 6)
                Text("İşlemci")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                Text(String(format: "%%%d", monitor.cpuPercentInt))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.primaryText)
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Theme.subtleText)
            }

            SparklineGraph(values: monitor.cpuHistory, color: Theme.skyBlue)
                .frame(height: 40)

            Text("Uygulama yüklerini gör")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.subtleText)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ProCardSurface(cornerRadius: 12, isHovered: hoveredID == "cpu"))
        .contentShape(Rectangle())
        .onHover { h in hoveredID = h ? "cpu" : (hoveredID == "cpu" ? nil : hoveredID) }
        .onTapGesture {
            monitor.refreshTopConsumers()
            withAnimation(.easeOut(duration: 0.16)) { page = .cpu }
        }
    }

    private var networkTile: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SemanticIconBadge(symbol: "network", tint: Theme.skyBlue, boxSize: 22, iconSize: 11, cornerRadius: 6)
                Text("Ağ")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                Text("Canlı Trafik ›")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.subtleText)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.successGreen)
                    Text(formatSpeed(monitor.netIn))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.primaryText)
                        .monospacedDigit()
                }
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.skyBlue)
                    Text(formatSpeed(monitor.netOut))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.primaryText)
                        .monospacedDigit()
                }
            }

            Text(
                monitor.lastSpeedTest.map {
                    String(format: "Son test: ↓%.0f / ↑%.0f Mbps", $0.downloadMbps, $0.uploadMbps)
                } ?? (monitor.speedTestError ?? "Canlı trafik ve hız testi")
            )
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.subtleText)
            .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ProCardSurface(cornerRadius: 12, isHovered: hoveredID == "net"))
        .contentShape(Rectangle())
        .onHover { h in hoveredID = h ? "net" : (hoveredID == "net" ? nil : hoveredID) }
        .onTapGesture {
            monitor.refreshTopNetworkConsumers()
            withAnimation(.easeOut(duration: 0.16)) { page = .network }
        }
    }

    // MARK: - 1. Bellek Detay Ekranı (Üst Başlık Sabit + İçerik Kaydırılabilir!)

    private var memoryDetailView: some View {
        let pressureTint = monitor.memoryPressureTint
        return VStack(alignment: .leading, spacing: 10) {
            detailHeader(title: "Bellek (RAM)", icon: "memorychip", tint: Theme.successGreen) {
                Button {
                    freeRAM()
                } label: {
                    if freeingRAM {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("RAM Boşalt")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.primaryBtnFg)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(ProPrimaryFill(shape: Capsule()))
                    }
                }
                .buttonStyle(.plain)
                .disabled(freeingRAM)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("\(monitor.memoryUsed.formattedMemory) / \(monitor.memoryTotal.formattedMemory)")
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.primaryText)
                            Spacer()
                            Text(monitor.memoryPressureBadgeText)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(pressureTint)
                        }
                        Text(monitor.memoryPressureShortDescription)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.subtleText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(11)
                    .background(ProCardSurface(cornerRadius: 12))

                    HStack(spacing: 8) {
                        metricMiniBox(label: "Uygulama", value: monitor.memApp.formattedMemory, color: Theme.primaryText)
                        metricMiniBox(label: "Bağlı (Wired)", value: monitor.memWired.formattedMemory, color: Theme.primaryText)
                    }
                    HStack(spacing: 8) {
                        metricMiniBox(label: "Sıkıştırılmış", value: monitor.memCompressed.formattedMemory, color: Theme.primaryText)
                        metricMiniBox(label: "Önbellek", value: monitor.memCached.formattedMemory, color: Theme.primaryText)
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("EN ÇOK BELLEK KULLANAN UYGULAMALAR")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.faintText)
                            Spacer()
                            if monitor.refreshingConsumers {
                                ProgressView().controlSize(.mini)
                            } else {
                                Button { monitor.refreshTopConsumers(manual: true) } label: {
                                    Label("Yenile", systemImage: "arrow.clockwise")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Theme.subtleText)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(monitor.topMemConsumers) { p in
                            consumerRow(p, rightText: p.memoryBytes.formattedMemory, highlight: false)
                        }

                        Button {
                            onOpenMainWindow(.memoryMonitor)
                        } label: {
                            Label("Tüm Bellek Detaylarını Uygulamada Aç ›", systemImage: "arrow.up.forward.app.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.primaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.neutralBtnFill).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                    .padding(11)
                    .background(ProCardSurface(cornerRadius: 12))
                }
                .padding(.trailing, 2)
            }
        }
    }

    // MARK: - 2. İşlemci (CPU) Detay Ekranı (Sabit Başlık + Gruplanmış Uygulamalar!)

    private var cpuDetailView: some View {
        VStack(alignment: .leading, spacing: 10) {
            detailHeader(title: "İşlemci (CPU)", icon: "cpu.fill", tint: Theme.skyBlue) {
                Text("\(monitor.coreCount) Çekirdek")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.subtleText)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(String(format: "Toplam Yük: %%%d", monitor.cpuPercentInt))
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.primaryText)
                                .monospacedDigit()
                            Spacer()
                            Text(String(format: "Ort: %.2f · %.2f · %.2f", monitor.loadAverage.0, monitor.loadAverage.1, monitor.loadAverage.2))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Theme.subtleText)
                        }

                        SparklineGraph(values: monitor.cpuHistory, color: Theme.skyBlue)
                            .frame(height: 50)

                        HStack(spacing: 8) {
                            metricMiniBox(label: "Kullanıcı", value: String(format: "%%%.1f", monitor.cpuUser * 100), color: Theme.primaryText)
                            metricMiniBox(label: "Sistem", value: String(format: "%%%.1f", monitor.cpuSystem * 100), color: Theme.primaryText)
                            metricMiniBox(label: "Boşta", value: String(format: "%%%.1f", monitor.cpuIdle * 100), color: Theme.primaryText)
                        }
                    }
                    .padding(11)
                    .background(ProCardSurface(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("EN ÇOK CPU KULLANANLAR (TOPLAM MAC YÜKÜ)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.faintText)
                            Spacer()
                            if monitor.refreshingConsumers {
                                ProgressView().controlSize(.mini)
                            } else {
                                Button { monitor.refreshTopConsumers(manual: true) } label: {
                                    Label("Yenile", systemImage: "arrow.clockwise")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Theme.subtleText)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if monitor.topCPUConsumers.isEmpty {
                            Text("Şu an işlemciyi yoran bir uygulama yok.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.subtleText)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(monitor.topCPUConsumers) { p in
                                consumerRow(p, rightText: String(format: "%%%.1f", p.cpu), highlight: p.cpu > 35)
                            }
                        }

                        Button {
                            onOpenMainWindow(.cpuMonitor)
                        } label: {
                            Label("Tüm İşlemci Detaylarını Uygulamada Aç ›", systemImage: "arrow.up.forward.app.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.primaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.neutralBtnFill).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                    .padding(11)
                    .background(ProCardSurface(cornerRadius: 12))
                }
                .padding(.trailing, 2)
            }
        }
    }

    private func consumerRow(_ p: TopConsumer, rightText: String, highlight: Bool) -> some View {
        HStack(spacing: 8) {
            if let icon = p.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.subtleText)
                    .frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(p.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !p.subtitle.isEmpty {
                    Text(p.subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.faintText)
                }
            }
            Spacer()
            Text(rightText)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(highlight ? Theme.warningAmber : Theme.primaryText)
                .monospacedDigit()
        }
        .padding(.vertical, 3)
    }

    // MARK: - 3. Ağ & Speed Test Detay Ekranı

    private var networkDetailView: some View {
        let peakScale = max(monitor.peakNetIn, monitor.peakNetOut, 1024)
        let normDown = monitor.netInHistory.map { min(1.0, $0 / peakScale) }
        let normUp = monitor.netOutHistory.map { min(1.0, $0 / peakScale) }

        return VStack(alignment: .leading, spacing: 10) {
            detailHeader(title: "Ağ ve Canlı Trafik", icon: "network", tint: Theme.skyBlue) {
                Text("\(monitor.activeInterface) · \(monitor.localIP)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.subtleText)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    // 1. Anlık İndirme / Yükleme Hızı + Canlı Dalga Grafiği
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            metricMiniBox(
                                label: "Anlık İndirme",
                                value: "↓ " + formatSpeed(monitor.netIn),
                                color: Theme.primaryText
                            )
                            metricMiniBox(
                                label: "Anlık Yükleme",
                                value: "↑ " + formatSpeed(monitor.netOut),
                                color: Theme.primaryText
                            )
                        }

                        ZStack(alignment: .topTrailing) {
                            SparklineGraph(values: normDown, color: Theme.successGreen)
                            SparklineGraph(values: normUp, color: Theme.skyBlue)
                            Text("Tepe: \(formatSpeed(peakScale))")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Theme.subtleText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.black.opacity(0.35)))
                        }
                        .frame(height: 44)

                        HStack {
                            Text("Oturum Toplamı: ↓ \(Int64(clamping: monitor.totalNetIn).formattedBytes)")
                            Spacer()
                            Text("↑ \(Int64(clamping: monitor.totalNetOut).formattedBytes)")
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.faintText)
                    }
                    .padding(11)
                    .background(ProCardSurface(cornerRadius: 12))

                    // 2. Canlı Ağ Kullanan Uygulamalar
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("ANLIK AĞ TRAFİĞİ (UYGULAMALAR)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.faintText)
                            Spacer()
                            if monitor.refreshingNetworkConsumers {
                                ProgressView().controlSize(.mini)
                            } else {
                                Button { monitor.refreshTopNetworkConsumers(manual: true) } label: {
                                    Label("Yenile", systemImage: "arrow.clockwise")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Theme.subtleText)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if monitor.topNetworkConsumers.isEmpty {
                            Text(monitor.refreshingNetworkConsumers ? "Canlı uygulama trafiği ölçülüyor…" : "Şu an aktif ağ trafiği yapan uygulama yok.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.subtleText)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(monitor.topNetworkConsumers) { app in
                                networkConsumerRow(app)
                            }
                        }

                        Button {
                            onOpenMainWindow(.networkMonitor)
                        } label: {
                            Label("Tüm Ağ Trafiğini Uygulamada Gör ›", systemImage: "arrow.up.forward.app.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.primaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.neutralBtnFill).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 3)
                    }
                    .padding(11)
                    .background(ProCardSurface(cornerRadius: 12))

                    // 3. Bağlantı Hızı ve Bufferbloat Testi
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Bağlantı Hızı ve Bufferbloat Testi", systemImage: "speedometer")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(Theme.primaryText)

                        if monitor.speedTesting {
                            VStack(spacing: 8) {
                                ProgressView().controlSize(.regular)
                                Text(monitor.speedTestStatus)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.subtleText)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        } else if let res = monitor.lastSpeedTest {
                            HStack(spacing: 8) {
                                metricMiniBox(label: "İndirme", value: String(format: "%.1f Mbps", res.downloadMbps), color: Theme.primaryText)
                                metricMiniBox(label: "Yükleme", value: String(format: "%.1f Mbps", res.uploadMbps), color: Theme.primaryText)
                            }
                            HStack(spacing: 8) {
                                metricMiniBox(label: "Boşta Ping", value: res.idlePingMs != nil ? String(format: "%.0f ms", res.idlePingMs!) : "—", color: Theme.primaryText)
                                metricMiniBox(label: "Yük Altı Yanıt", value: res.rpm != nil ? "\(res.rpm!) RPM" : "—", color: (res.rpm ?? 0) >= 800 ? Theme.successGreen : Theme.warningAmber)
                            }
                            Text("Kalite: \(res.bufferbloatLabel)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle((res.rpm ?? 0) >= 800 ? Theme.successGreen : Theme.warningAmber)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if let err = monitor.speedTestError {
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.warningAmber)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("İndirme/yükleme hızınızı, boşta ping süresini ve yük altındaki bufferbloat (RPM) kalitesini ölçer.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.subtleText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            monitor.runSpeedTest()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                Text(monitor.lastSpeedTest == nil ? "Hız Testini Başlat" : "Yeniden Test Et")
                            }
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.primaryBtnFg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(ProPrimaryFill(shape: RoundedRectangle(cornerRadius: 9, style: .continuous)))
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.speedTesting)
                    }
                    .padding(12)
                    .background(ProCardSurface(cornerRadius: 12))
                }
                .padding(.trailing, 2)
            }
        }
    }

    private func networkConsumerRow(_ app: AppNetworkUsage) -> some View {
        let isActive = app.activeSpeedBps >= 32
        return HStack(spacing: 8) {
            if let icon = monitor.cachedIcon(for: app.bundlePath) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: app.isSystemService ? "network" : "globe")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.iconSecondary)
                    .frame(width: 20, height: 20)
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(app.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if isActive {
                        Circle()
                            .fill(Theme.successGreen)
                            .frame(width: 5.5, height: 5.5)
                    }
                }
                Text("Toplam: ↓\(Int64(app.totalInBytes).formattedBytes) · ↑\(Int64(app.totalOutBytes).formattedBytes)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.faintText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isActive {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("↓ " + formatSpeed(app.downloadBps))
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(app.downloadBps >= 1 ? Theme.successGreen : Theme.faintText)
                        .monospacedDigit()
                    Text("↑ " + formatSpeed(app.uploadBps))
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(app.uploadBps >= 1 ? Theme.primaryText : Theme.faintText)
                        .monospacedDigit()
                }
            } else {
                Text(Int64(app.totalCombinedBytes).formattedBytes)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.subtleText)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - 4. Disk Detay Ekranı (Tam Dolu Tasarım, Üst/Alt Boş Bar Yok!)

    private var diskDetailView: some View {
        let free = max(0, monitor.diskTotal - monitor.diskUsed)
        return VStack(alignment: .leading, spacing: 12) {
            detailHeader(title: "Macintosh HD", icon: "internaldrive.fill", tint: Theme.skyBlue) {
                Text(String(format: "%%%.0f Dolu", monitor.diskRatio * 100))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.subtleText)
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(free.formattedBytes)
                            .font(.system(size: 26, weight: .heavy, design: .rounded))
                            .foregroundStyle(Theme.primaryText)
                        Text("kullanılabilir")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.subtleText)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.skyBlue.opacity(0.12))
                            Capsule()
                                .fill(Theme.skyBlue)
                                .frame(width: max(8, geo.size.width * monitor.diskRatio))
                        }
                    }
                    .frame(height: 6)
                }

                HStack(spacing: 8) {
                    metricMiniBox(label: "Toplam Kapasite", value: monitor.diskTotal.formattedBytes, color: Theme.primaryText)
                    metricMiniBox(label: "Kullanılan Alan", value: monitor.diskUsed.formattedBytes, color: Theme.primaryText)
                }

                metricMiniBox(label: "Çöp Kutusu Durumu", value: trashSubtitle, color: Theme.primaryText)
            }
            .padding(13)
            .background(ProCardSurface(cornerRadius: 12))

            VStack(spacing: 8) {
                Button {
                    onOpenMainWindow(.diskMonitor)
                } label: {
                    Label("Kapsamlı Disk Analizini Uygulamada Aç ›", systemImage: "chart.pie.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.primaryBtnFg)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(ProPrimaryFill(shape: RoundedRectangle(cornerRadius: 9, style: .continuous)))
                }
                .buttonStyle(.plain)

                Button {
                    onOpenMainWindow(.systemJunk)
                } label: {
                    Label("Sistem Çöpü Taramasını Aç", systemImage: "sparkles")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 9)
                                .fill(Theme.neutralBtnFill)
                                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.neutralBtnStroke, lineWidth: 1))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/"))
                } label: {
                    Label("Macintosh HD'yi Finder'da Aç", systemImage: "folder.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(ProCardSurface(cornerRadius: 9))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Sabit Üst Başlık (Asla Kaybolmaz)

    private func detailHeader<Trailing: View>(
        title: String,
        icon: String,
        tint: Color,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { page = .overview }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("Geri")
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Theme.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Theme.neutralBtnFill).overlay(Capsule().strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
            }
            .buttonStyle(.plain)

            SemanticIconBadge(symbol: icon, tint: tint, boxSize: 22, iconSize: 11, cornerRadius: 6)
            Text(title)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
            Spacer()
            trailing()
        }
    }

    private func metricMiniBox(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.subtleText)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.045)))
    }

    // MARK: - Yardımcılar

    private var uptimeString: String {
        let sec = Int(ProcessInfo.processInfo.systemUptime)
        let days = sec / 86400
        let hours = (sec % 86400) / 3600
        let mins = (sec % 3600) / 60
        if days > 0 { return "Açık: \(days)g \(hours)sa" }
        return "Açık: \(hours)sa \(mins)dk"
    }

    private func formatSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 { return String(format: "%.0f B/sn", bytesPerSec) }
        if bytesPerSec < 1024 * 1024 { return String(format: "%.1f KB/sn", bytesPerSec / 1024) }
        return String(format: "%.2f MB/sn", bytesPerSec / (1024 * 1024))
    }

    private func refreshTrash() {
        Task {
            trashState = await TrashService.inspect()
        }
    }

    private func emptyTrash() {
        emptyingTrash = true
        trashErrorNotice = nil
        Task {
            let outcome = await TrashService.empty()
            emptyingTrash = false
            trashErrorNotice = outcome.userErrorMessage
            refreshTrash()
            monitor.updateFull()
        }
    }

    private func freeRAM() {
        freeingRAM = true
        Task {
            _ = await Shell.freeRAMPasswordlessOrSetup()
            freeingRAM = false
            monitor.updateFull()
            if page == .memory { monitor.refreshTopConsumers() }
        }
    }
}

struct SparklineGraph: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts = values.isEmpty ? [0.0] : values
            let step = pts.count > 1 ? w / CGFloat(pts.count - 1) : w

            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h))
                    for (idx, v) in pts.enumerated() {
                        let x = CGFloat(idx) * step
                        let y = h - CGFloat(min(max(v, 0), 1)) * (h - 4) - 2
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                }
                .fill(color.opacity(0.10))

                Path { path in
                    for (idx, v) in pts.enumerated() {
                        let x = CGFloat(idx) * step
                        let y = h - CGFloat(min(max(v, 0), 1)) * (h - 4) - 2
                        if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                        else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
