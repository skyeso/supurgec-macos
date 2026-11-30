import SwiftUI
import AppKit

struct FanControlView: View {
    @ObservedObject var monitor = SystemMonitor.shared
    var onNavigate: (NavModule) -> Void

    @ViewState private var selectedCategory: ThermalSensorCategory? = nil
    @ViewState private var sliderRPMs: [Int: Double] = [:]
    @ViewState private var searchText: String = ""

    private let colors = NavModule.fanMonitor.accentColors
    private let tabs: [NavModule] = [.memoryMonitor, .cpuMonitor, .fanMonitor, .diskMonitor, .networkMonitor]

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                topBar

                if let msg = monitor.fanControlMessage {
                    HStack(spacing: 8) {
                        Image(systemName: msg.hasPrefix("✓") ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(msg.hasPrefix("✓") ? Theme.successGreen : .orange)
                        Text(msg)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                        Spacer()
                        Button {
                            monitor.fanControlMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.subtleText)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill((msg.hasPrefix("✓") ? Theme.successGreen : Color.orange).opacity(0.16))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11)
                                    .strokeBorder((msg.hasPrefix("✓") ? Theme.successGreen : Color.orange).opacity(0.35), lineWidth: 1)
                            )
                    )
                }

                thermalSummaryRow
                fanControlDeck
                thermalSensorsGridCard
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            monitor.readThermalAndFans()
            syncSlidersWithFans()
            monitor.prepareFanControl()
        }
        .onChange(of: monitor.fans.count) { _, _ in
            syncSlidersWithFans()
        }
    }

    private func syncSlidersWithFans() {
        for f in monitor.fans {
            if sliderRPMs[f.id] == nil {
                let initial = f.targetRPM >= f.minRPM ? f.targetRPM : max(f.minRPM, f.actualRPM)
                sliderRPMs[f.id] = min(max(initial, f.minRPM), f.maxRPM)
            }
        }
    }

    // MARK: - Üst Başlık ve Hızlı Sekme Geçişi

    private var topBar: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Image(systemName: NavModule.fanMonitor.icon)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(NavModule.fanMonitor.primaryAccent)
                    Text("Fan ve Sıcaklık Merkezi")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                Text(NavModule.fanMonitor.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.subtleText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                ForEach(tabs) { tab in
                    let active = (tab == .fanMonitor)
                    Button {
                        onNavigate(tab)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(tab.shortTitle)
                                .font(.system(size: 12, weight: active ? .bold : .medium, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(active ? .white : Theme.subtleText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(
                                    active
                                        ? LinearGradient(colors: tab.accentColors, startPoint: .leading, endPoint: .trailing)
                                        : LinearGradient(colors: [.clear, .clear], startPoint: .leading, endPoint: .trailing)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .fixedSize(horizontal: true, vertical: false)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.07))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.11), lineWidth: 1))
            )
        }
    }

    // MARK: - 1. Üst Termal Özet Kartları (CPU / GPU / SSD / Batarya)

    private var thermalSummaryRow: some View {
        HStack(spacing: 12) {
            thermalGaugeCard(
                title: "İşlemci (CPU) Ort.",
                celsius: monitor.cpuTemperature,
                subtitle: String(format: "En sıcak çekirdek: %.0f°C", monitor.cpuMaxTemperature),
                icon: "cpu.fill",
                tint: ThermalSensorCategory.cpu.tint
            )
            thermalGaugeCard(
                title: "Grafik (GPU) Ort.",
                celsius: monitor.gpuTemperature,
                subtitle: "\(monitor.thermalSensors.filter { $0.category == .gpu }.count) aktif grafik sensörü",
                icon: "sparkles.tv.fill",
                tint: ThermalSensorCategory.gpu.tint
            )
            thermalGaugeCard(
                title: "NVMe SSD Depolama",
                celsius: monitor.ssdTemperature,
                subtitle: "NAND flash kontrolcüsü",
                icon: "internaldrive.fill",
                tint: ThermalSensorCategory.storage.tint
            )
            thermalGaugeCard(
                title: "Batarya & Güç",
                celsius: monitor.batteryTemperature,
                subtitle: "Pil hücreleri & güç devresi",
                icon: "battery.100percent.bolt",
                tint: ThermalSensorCategory.battery.tint
            )
        }
    }

    private func thermalGaugeCard(title: String, celsius: Double, subtitle: String, icon: String, tint: Color) -> some View {
        let ratio = min(max((celsius - 20.0) / 85.0, 0.05), 1.0)
        let badgeColor: Color = celsius >= 88 ? .red : (celsius >= 72 ? .orange : Theme.successGreen)
        let badgeText: String = celsius >= 88 ? "Sıcak" : (celsius >= 72 ? "Yüksek" : "İdeal")

        return GlassCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tint.opacity(0.20))
                            .frame(width: 32, height: 32)
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                    Spacer()
                    Text(badgeText)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(badgeColor.opacity(0.16)))
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(String(format: "%.1f", celsius))
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    Text("°C")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.10))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [Theme.successGreen, tint, badgeColor],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(6, geo.size.width * ratio))
                        }
                    }
                    .frame(height: 5)

                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.faintText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
        }
    }

    // MARK: - 2. Macs Fan Control Tarzı Fan Hızı Kontrol Paneli

    private var fanControlDeck: some View {
        GlassCard(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Image(systemName: "fanblades.fill")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(colors[0])
                            Text("Fan Hızı Kontrol Stüdyosu (AppleSMC)")
                                .font(.system(size: 16.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        Text("Hazır soğutma profillerinden birini seçin veya kaydırıcı ile istediğiniz sabit devir (RPM) hızını doğrudan SMC'ye uygulayın.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.subtleText)
                    }
                    Spacer()

                    if monitor.isApplyingFanControl {
                        Text("Uygulanıyor…")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.cyan.opacity(0.85))
                            .transition(.opacity)
                    }
                    Button {
                        monitor.applyFanPreset(.auto)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11.5, weight: .bold))
                            Text("Otomatik (macOS) Moda Dön")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.10))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Hızlı Profil Butonları
                HStack(spacing: 10) {
                    ForEach([FanControlPreset.auto, .silent, .balanced, .turbo]) { preset in
                        presetButton(preset)
                    }
                }

                Divider().overlay(Color.white.opacity(0.09))

                if monitor.fans.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "fan.slash.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(Theme.subtleText)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Fiziksel Fan Algılanmadı (Fansız Mac veya Pasif Soğutma)")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(.white)
                            Text("Bu Mac modelinde AppleSMC üzerinde aktif fan kaydı (FNum) bulunamadı. Tüm CPU/GPU termal sensörlerini aşağıdan canlı izleyebilirsiniz.")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.subtleText)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)))
                } else {
                    VStack(spacing: 12) {
                        ForEach(monitor.fans) { fan in
                            fanRowCard(fan)
                        }
                    }
                }

                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(helperInstalled ? "Fan yardımcısı kurulu" : "İlk fan komutunda yönetici izni istenir")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundStyle(helperInstalled ? Theme.successGreen : .orange)
                        Text("Süpürgeç fan yazımı için yalnızca fan komutlarını çalıştıran root yetkili bir yardımcı kullanır. Yardımcı güncel değilse ilk komutta macOS parolası istenerek otomatik yenilenir. Apple Silicon'da macOS kilidi devreye girerse Ftst anahtarı otomatik denenir; yine de fan manuel moda geçmezse sistem koruması devrede demektir. Manuel moddan çıkmak için mutlaka «Otomatik (macOS) Moda Dön» seçeneğini kullanın.")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.subtleText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(11)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.cyan.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.cyan.opacity(0.16), lineWidth: 1))
                )
            }
        }
    }

    private var helperInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: SMCBridge.helperPath)
            && FileManager.default.fileExists(atPath: Shell.sudoersPath)
    }

    private func presetButton(_ preset: FanControlPreset) -> some View {
        let selected = monitor.activeFanPreset == preset
        return Button {
            for f in monitor.fans {
                switch preset {
                case .auto, .silent:
                    sliderRPMs[f.id] = f.minRPM
                case .balanced:
                    sliderRPMs[f.id] = ((f.minRPM + (f.maxRPM - f.minRPM) * 0.50) / 50.0).rounded() * 50.0
                case .turbo:
                    sliderRPMs[f.id] = f.maxRPM
                case .custom:
                    break
                }
            }
            monitor.applyFanPreset(preset)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: preset.icon)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(selected ? .white : colors[0])
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white)
                    }
                }
                Text(preset.title)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(preset.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? .white.opacity(0.85) : Theme.faintText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        selected
                            ? LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [Color.white.opacity(0.05), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(selected ? Color.white.opacity(0.35) : Color.white.opacity(0.09), lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(monitor.fans.isEmpty)
    }

    private func fanRowCard(_ fan: FanReading) -> some View {
        let currentSliderVal = sliderRPMs[fan.id] ?? max(fan.minRPM, fan.targetRPM > 0 ? fan.targetRPM : fan.minRPM)
        let isSpinning = fan.actualRPM > 50

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [colors[0].opacity(0.28), .clear],
                                center: .center,
                                startRadius: 4,
                                endRadius: 28
                            )
                        )
                        .frame(width: 52, height: 52)
                    Image(systemName: "fanblades.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(isSpinning ? colors[0] : Theme.subtleText)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(fan.name)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text(fan.isManualMode ? "MANUEL KONTROL" : "OTOMATİK (macOS)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(fan.isManualMode ? .orange : Theme.successGreen)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule()
                                    .fill((fan.isManualMode ? Color.orange : Theme.successGreen).opacity(0.18))
                            )
                    }

                    Text(String(format: "Minimum: %.0f RPM  ·  Maksimum: %.0f RPM  ·  Hedef: %.0f RPM", fan.minRPM, fan.maxRPM, fan.targetRPM))
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.subtleText)
                        .monospacedDigit()
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(isSpinning ? String(format: "%.0f", fan.actualRPM) : "0")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                        Text("RPM")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundStyle(colors[0])
                    }
                    Text(isSpinning ? "Kapasitenin %\(fan.percentOfMax)'i" : "Sessiz Beklemede (0 RPM)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isSpinning ? Theme.subtleText : Theme.faintText)
                }
            }

            // Özel RPM Kaydırıcı ve Hızlı Yüzde Butonları
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("İstediğiniz Fan Devrini Seçin:")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))

                    Text(String(format: "%.0f RPM", currentSliderVal))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(colors[0])
                        .monospacedDigit()

                    Spacer()

                    // Hızlı % Butonları
                    HStack(spacing: 6) {
                        ForEach([("Min", 0.0), ("%25", 0.25), ("%50", 0.50), ("%75", 0.75), ("Maks", 1.0)], id: \.0) { label, pct in
                            let rawTarget = fan.minRPM + (fan.maxRPM - fan.minRPM) * pct
                            let target: Double = (pct == 0.0) ? fan.minRPM : ((pct == 1.0) ? fan.maxRPM : (rawTarget / 50.0).rounded() * 50.0)
                            let isCurrentTarget = fan.isManualMode && abs(fan.targetRPM - target) < 65
                            Button {
                                sliderRPMs[fan.id] = target
                                monitor.setCustomFanRPM(fanIndex: fan.id, rpm: target)
                            } label: {
                                Text(label)
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        Capsule()
                                            .fill(isCurrentTarget ? colors[0].opacity(0.55) : Color.white.opacity(0.09))
                                            .overlay(Capsule().strokeBorder(isCurrentTarget ? colors[0] : Color.white.opacity(0.14), lineWidth: 1))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 14) {
                    Text(String(format: "%.0f", fan.minRPM))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.faintText)
                        .monospacedDigit()

                    Slider(
                        value: Binding(
                            get: { min(max(sliderRPMs[fan.id] ?? fan.minRPM, fan.minRPM), fan.maxRPM) },
                            set: { newVal in
                                let clamped = min(max(newVal, fan.minRPM), fan.maxRPM)
                                sliderRPMs[fan.id] = clamped
                                monitor.setCustomFanRPMDebounced(fanIndex: fan.id, rpm: clamped)
                            }
                        ),
                        in: fan.minRPM...max(fan.minRPM + 100, fan.maxRPM),
                        onEditingChanged: { editing in
                            // Sürükleme bitince son değeri anında uygula (debounce'u ezer).
                            if !editing {
                                let target = min(max(sliderRPMs[fan.id] ?? fan.minRPM, fan.minRPM), fan.maxRPM)
                                monitor.setCustomFanRPM(fanIndex: fan.id, rpm: target)
                            }
                        }
                    )
                    .tint(colors[0])

                    Text(String(format: "%.0f", fan.maxRPM))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.faintText)
                        .monospacedDigit()

                    Button {
                        let target = min(max(sliderRPMs[fan.id] ?? fan.minRPM, fan.minRPM), fan.maxRPM)
                        monitor.setCustomFanRPM(fanIndex: fan.id, rpm: target)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("Hızı Uygula")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        )
    }

    // MARK: - 3. Canlı Donanım Sıcaklık Sensörleri Tablosu (Macs Fan Control Tarzı Detaylı Liste)

    private var filteredSensors: [ThermalSensorReading] {
        monitor.thermalSensors.filter { s in
            if let cat = selectedCategory, s.category != cat { return false }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                return s.name.lowercased().contains(q) || s.rawKey.lowercased().contains(q)
            }
            return true
        }
    }

    private var thermalSensorsGridCard: some View {
        GlassCard(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Canlı Donanım Sıcaklık Sensörleri (\(filteredSensors.count))", systemImage: "thermometer.high")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("AppleSMC ve PMU üzerinden okunan gerçek zamanlı çekirdek, grafik, bellek, SSD ve batarya sıcaklıkları")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.subtleText)
                    }
                    Spacer()

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faintText)
                        TextField("Sensör veya anahtar ara (örn. GPU, Tp01)…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(.white)
                            .frame(width: 210)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                    )
                }

                // Kategori Filtre Hapları
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        categoryFilterPill(nil, title: "Tümü (\(monitor.thermalSensors.count))", icon: "square.grid.2x2.fill", tint: colors[0])
                        ForEach(ThermalSensorCategory.allCases) { cat in
                            let count = monitor.thermalSensors.filter { $0.category == cat }.count
                            if count > 0 {
                                categoryFilterPill(cat, title: "\(cat.rawValue) (\(count))", icon: cat.icon, tint: cat.tint)
                            }
                        }
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(filteredSensors) { sensor in
                        sensorItemRow(sensor)
                    }
                }
            }
        }
    }

    private func categoryFilterPill(_ category: ThermalSensorCategory?, title: String, icon: String, tint: Color) -> some View {
        let active = selectedCategory == category
        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                selectedCategory = category
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(active ? .white : tint)
                Text(title)
                    .font(.system(size: 12, weight: active ? .bold : .medium, design: .rounded))
                    .foregroundStyle(active ? .white : .white.opacity(0.82))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(active ? tint.opacity(0.35) : Color.white.opacity(0.05))
                    .overlay(Capsule().strokeBorder(active ? tint.opacity(0.75) : Color.white.opacity(0.09), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    private func sensorItemRow(_ sensor: ThermalSensorReading) -> some View {
        let barRatio = min(max((sensor.celsius - 20.0) / 85.0, 0.05), 1.0)
        return HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(sensor.category.tint.opacity(0.16))
                    .frame(width: 32, height: 32)
                Image(systemName: sensor.category.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(sensor.category.tint)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(sensor.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Text(sensor.rawKey)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.faintText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06)))
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [sensor.category.tint, sensor.statusColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(5, geo.size.width * barRatio))
                    }
                }
                .frame(height: 4)
            }

            VStack(alignment: .trailing, spacing: 1) {
                Text(String(format: "%.1f°C", sensor.celsius))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Text(sensor.statusLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(sensor.statusColor)
            }
            .frame(width: 58, alignment: .trailing)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
        )
    }
}
