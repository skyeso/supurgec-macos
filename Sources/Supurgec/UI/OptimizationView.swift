import SwiftUI
import AppKit

struct OptimizationView: View {
    enum Tab: String, CaseIterable {
        case agents = "Başlangıç Servisleri"
        case login = "Giriş Öğeleri"
        case processes = "Ağır Tüketiciler"

        var icon: String {
            switch self {
            case .agents: return "gearshape.arrow.triangle.2.circlepath"
            case .login: return "person.crop.circle.badge.checkmark"
            case .processes: return "flame.fill"
            }
        }
    }

    @ObservedObject var model: OptimizationModel
    @ViewState private var tab: Tab = .agents
    @ViewState private var scopeFilter: LaunchItem.Scope? = nil
    @ViewState private var onlySafeToDisable = false

    private let colors = NavModule.optimization.accentColors

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Optimizasyon")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Teknik terimler olmadan hangi servisin ne işe yaradığını görün ve kaynak tüketen uygulamaları sıralayın")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.subtleText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    model.refresh(manual: true)
                } label: {
                    HStack(spacing: 6) {
                        if model.isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(model.isRefreshing ? "Ölçülüyor…" : "Yenile")
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .disabled(model.isRefreshing)
            }
            .padding(.top, 8)

            HStack(spacing: 12) {
                let safeCount = model.launchAgents.filter { $0.recommendation == .safeToDisable || $0.recommendation == .orphaned }.count
                tabCard(.agents, count: "\(model.launchAgents.count) servis (\(safeCount) gereksiz)", subtitle: "Arka plan güncelleyici ve yardımcıları")
                tabCard(.login, count: "\(model.loginItems.count) öğe", subtitle: "Oturum açılış uygulamaları")
                tabCard(.processes, count: "\(model.processes.count) uygulama", subtitle: "Çoktan aza sıralı CPU & RAM")
            }

            if let msg = model.message {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundStyle(colors[0])
                    Text(msg)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.pendingAdminKill != nil {
                        Button {
                            model.confirmAdminKill()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.open.fill")
                                    .font(.system(size: 10.5))
                                Text("Yönetici İzniyle Sonlandır")
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Theme.warningAmber.opacity(0.28)).overlay(Capsule().strokeBorder(Theme.warningAmber.opacity(0.6), lineWidth: 1)))
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        model.message = nil
                        model.pendingAdminKill = nil
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Theme.subtleText)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
            }

            GlassCard(padding: 16) {
                switch tab {
                case .agents:
                    launchAgentsList
                case .login:
                    loginItemsList
                case .processes:
                    processesList
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.loadMissingSources() }
        .task(id: tab) {
            if tab == .login && !model.loaded.contains(.login) {
                await model.refreshLoginItemsAsync()
            }
            guard tab == .processes else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4.0))
                guard !Task.isCancelled else { break }
                model.refreshProcesses(manual: false)
            }
        }
    }

    private func tabCard(_ t: Tab, count: String, subtitle: String) -> some View {
        let active = tab == t
        let tabTint: Color = (t == .processes) ? Theme.warningAmber : (t == .agents ? Theme.successGreen : Theme.skyBlue)
        return Button {
            tab = t
        } label: {
            HStack(alignment: .top, spacing: 11) {
                SemanticIconBadge(
                    symbol: t.icon,
                    tint: active ? Theme.skyBlue : tabTint,
                    boxSize: 28,
                    iconSize: 14,
                    cornerRadius: 7
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.rawValue)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(active ? Color.white : Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.subtleText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(count)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(active ? Theme.skyBlue : Theme.subtleText)
                }
                Spacer(minLength: 0)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ProCardSurface(cornerRadius: 12, isSelected: active))
        }
        .buttonStyle(.plain)
    }

    // MARK: - İnsan Diliyle Açıklamalı Başlangıç Servisleri

    private var launchAgentsList: some View {
        let items = model.launchAgents.filter { item in
            let scopeMatch = (scopeFilter == nil || item.scope == scopeFilter)
            let recMatch = (!onlySafeToDisable || item.recommendation == .safeToDisable || item.recommendation == .orphaned)
            return scopeMatch && recMatch
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                scopePill(nil, title: "Tümü (\(model.launchAgents.count))")
                scopePill(.user, title: "Kullanıcı")
                scopePill(.global, title: "Tüm Kullanıcılar")
                scopePill(.daemon, title: "Sistem Servisi")

                Spacer()

                Toggle(isOn: $onlySafeToDisable) {
                    Text("Sadece güvenle kapatılabilirler")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.successGreen)
                }
                .toggleStyle(.checkbox)
            }

            if items.isEmpty {
                Text("Bu filtreye uygun başlangıç servisi bulunmuyor.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.subtleText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(items) { item in
                            let recColor = recommendationColor(item.recommendation)
                            HStack(alignment: .top, spacing: 13) {
                                if let icon = item.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 32, height: 32)
                                } else {
                                    Image(systemName: "gearshape.2.fill")
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(Theme.iconSecondary)
                                        .frame(width: 32, height: 32)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(item.friendlyTitle)
                                            .font(.system(size: 13.5, weight: .bold))
                                            .foregroundStyle(Theme.primaryText)
                                            .fixedSize(horizontal: false, vertical: true)

                                        HStack(spacing: 4) {
                                            Circle().fill(recColor).frame(width: 5, height: 5)
                                            Text(item.recommendation.badgeTitle)
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(Theme.subtleText)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.white.opacity(0.05)))

                                        Text(item.scope.rawValue)
                                            .font(.system(size: 10, weight: .medium))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color.white.opacity(0.05)))
                                            .foregroundStyle(Theme.subtleText)

                                        Text(item.stateDescription)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(item.isDisabled == false && item.isLoaded == true
                                                ? Theme.successGreen : Theme.warningAmber)
                                    }

                                    Text(item.plainExplanation)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.primaryText.opacity(0.88))
                                        .fixedSize(horizontal: false, vertical: true)

                                    Text(item.impactNote)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Theme.subtleText)
                                        .fixedSize(horizontal: false, vertical: true)

                                    Text("Teknik ad: \(item.label)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(Theme.faintText)
                                }

                                Spacer(minLength: 8)

                                HStack(spacing: 8) {
                                    RevealInFinderButton(url: item.url)
                                    if item.isDisabled == nil {
                                        Text("Durum bilinmiyor").foregroundStyle(Theme.subtleText)
                                    } else if item.isDisabled == true {
                                        Button("Etkinleştir") {
                                            model.enable(item)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Theme.successGreen)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            Capsule()
                                                .fill(Theme.successGreen.opacity(0.12))
                                                .overlay(Capsule().strokeBorder(Theme.successGreen.opacity(0.35), lineWidth: 1))
                                        )
                                        .fixedSize()
                                    } else {
                                        Button("Devre Dışı Bırak") {
                                            model.disable(item)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Theme.primaryText)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            Capsule()
                                                .fill(Theme.neutralBtnFill)
                                                .overlay(Capsule().strokeBorder(Theme.neutralBtnStroke, lineWidth: 1))
                                        )
                                        .fixedSize()
                                    }
                                }
                                .disabled(model.changingService != nil)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.white.opacity(0.035))
                                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
                            )
                        }
                    }
                }
            }
        }
    }

    private func recommendationColor(_ rec: ServiceRecommendation) -> Color {
        switch rec {
        case .orphaned: return Theme.dangerRed
        case .safeToDisable: return Theme.successGreen
        case .keepIfUsed: return Theme.warningAmber
        case .optional: return Theme.iconSecondary
        }
    }

    private func scopePill(_ scope: LaunchItem.Scope?, title: String) -> some View {
        let selected = scopeFilter == scope
        return Button {
            scopeFilter = scope
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(selected ? Theme.primaryText : Theme.subtleText)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(selected ? Theme.selectedFill : Color.white.opacity(0.04))
                        .overlay(Capsule().strokeBorder(selected ? Theme.selectedStroke : Color.clear, lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Giriş Öğeleri

    private var loginItemsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isLoading(.login) {
                ProgressView("Giriş öğeleri okunuyor…")
            } else if let err = model.loginItemsError {
                VStack(alignment: .leading, spacing: 10) {
                    Label(err, systemImage: "lock.shield")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.warningAmber)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Sistem Ayarları › Giriş Öğeleri'ni Aç") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(colors[0].opacity(0.35)))
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardStroke, lineWidth: 1)))
            } else if model.loginItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(Theme.successGreen)
                    Text("Kayıtlı klasik giriş öğesi bulunmuyor")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Modern macOS uygulamalarının arka plan servislerini soldaki 'Başlangıç Servisleri' sekmesinden sade açıklamalarla yönetebilirsiniz.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.subtleText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 460)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.loginItems, id: \.self) { name in
                            HStack {
                                Image(systemName: "app.badge.checkmark.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(colors[0])
                                Text(name)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("Kaldır") {
                                    model.removeLoginItem(name)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(colors[1].opacity(0.35)))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.035)))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Çoktan Aza Sıralı, Gruplanmış Ağır Tüketiciler

    private var processesList: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                Toggle(isOn: $model.showSystemProcesses) {
                    Text("Arka plan macOS servislerini de göster")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.subtleText)
                }
                .toggleStyle(.checkbox)

                Spacer()
                Text("Sırala:")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.subtleText)
                Picker("", selection: $model.sortOrder) {
                    ForEach(ProcessSortOrder.allCases) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 270)
            }

            HStack {
                Text("UYGULAMA / SÜREÇ")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("İŞLEMCİ (CPU)")
                    .frame(width: 105, alignment: .trailing)
                Text("BELLEK (RAM)")
                    .frame(width: 115, alignment: .trailing)
                Spacer().frame(width: 112)
            }
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(Theme.faintText)
            .padding(.horizontal, 12)

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.sortedProcesses) { proc in
                        HStack(spacing: 12) {
                            HStack(spacing: 10) {
                                if let icon = proc.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 28, height: 28)
                                } else {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 7)
                                            .fill(Color.white.opacity(0.08))
                                            .frame(width: 28, height: 28)
                                        Image(systemName: "gearshape.fill")
                                            .font(.system(size: 13))
                                            .foregroundStyle(Theme.subtleText)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(proc.name)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(proc.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.faintText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text(String(format: "%%%.1f", proc.cpu))
                                .font(.system(size: 13, weight: model.sortOrder == .cpu ? .bold : .medium, design: .rounded))
                                .foregroundStyle(proc.cpu > 40 ? Theme.warningAmber : (model.sortOrder == .cpu ? Theme.primaryText : Theme.subtleText))
                                .monospacedDigit()
                                .frame(width: 105, alignment: .trailing)

                            Text(proc.memoryBytes.formattedMemory)
                                .font(.system(size: 13, weight: model.sortOrder == .memory ? .bold : .medium, design: .rounded))
                                .foregroundStyle(model.sortOrder == .memory ? Theme.primaryText : Theme.subtleText)
                                .monospacedDigit()
                                .frame(width: 115, alignment: .trailing)

                            Group {
                                if proc.isSystemCritical {
                                    Text("Sistem Korumalı")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Theme.faintText)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(Color.white.opacity(0.05)))
                                } else {
                                    let isKilling = model.terminatingProcessIDs.contains(proc.id)
                                    Button {
                                        model.kill(proc)
                                    } label: {
                                        HStack(spacing: 5) {
                                            if isKilling {
                                                ProgressView().controlSize(.mini)
                                            }
                                            Text(isKilling ? "Kapatılıyor…" : "Sonlandır")
                                        }
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Theme.primaryText)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(Theme.neutralBtnFill).overlay(Capsule().strokeBorder(Theme.neutralBtnStroke, lineWidth: 1)))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isKilling)
                                }
                            }
                            .frame(width: 112, alignment: .trailing)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.035)))
                    }
                }
                .transaction { $0.animation = nil }
            }
        }
    }
}
