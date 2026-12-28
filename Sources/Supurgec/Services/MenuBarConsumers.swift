import AppKit

struct TopConsumer: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let bundlePath: String?
    let value: String
    let highlight: Bool
}

/// Popover tablolarının ömrü, menü çubuğundaki genel sayaçlardan bağımsızdır.
@MainActor
final class MenuBarConsumers: ObservableObject {
    enum Page: Sendable {
        case overview, memory, cpu, network, disk

        var interval: Duration? {
            switch self {
            case .cpu, .network: return .seconds(2)
            case .memory: return .milliseconds(2500)
            case .overview, .disk: return nil
            }
        }
    }

    enum Result: Sendable {
        case processes([TopConsumer])
        case network([AppNetworkUsage])
    }

    typealias Sample = @Sendable (Page, Bool) async -> Result
    private let sample: Sample
    private var loop: Task<Void, Never>?
    private var delay: Task<Void, Never>?
    private var refreshPending = false
    private var icons: [String: NSImage] = [:]

    @Published private(set) var page: Page = .overview
    @Published private(set) var cpu: [TopConsumer]?
    @Published private(set) var memory: [TopConsumer]?
    @Published private(set) var network: [AppNetworkUsage]?

    init(sample: @escaping Sample = { [sampler = MenuBarSampler()] page, first in
        await sampler.sample(page, first: first)
    }) {
        self.sample = sample
    }

    func select(_ next: Page) {
        guard next != page else { return }
        stop()
        page = next
        guard let interval = next.interval else { return }

        // Hızlı sekme geçişinde iptal edilen komutun da çıkmasını bekle.
        loop = Task { [weak self, previous = loop, sample] in
            await previous?.value
            var first = true
            while !Task.isCancelled, self != nil {
                let result = await sample(next, first)
                guard !Task.isCancelled, let self else { return }
                self.publish(result)
                first = false
                if self.refreshPending {
                    self.refreshPending = false
                    continue
                }
                let delay = Task<Void, Never> { try? await Task.sleep(for: interval) }
                self.delay = delay
                await delay.value
                self.delay = nil
            }
        }
    }

    func refresh() {
        guard page.interval != nil, loop?.isCancelled == false else { return }
        if let delay {
            delay.cancel()
        } else {
            // Tarama sürerken birden fazla tıklamayı tek istekte birleştir.
            refreshPending = true
        }
    }

    func stop() {
        loop?.cancel()
        delay?.cancel()
        delay = nil
        refreshPending = false
    }

    private func publish(_ result: Result) {
        // Geçici bir ps/nettop hatası son geçerli tabloyu silmesin.
        switch (page, result) {
        case (.cpu, .processes(let rows)):
            if rows != cpu && (cpu == nil || !rows.isEmpty) { cpu = rows }
        case (.memory, .processes(let rows)):
            if rows != memory && (memory == nil || !rows.isEmpty) { memory = rows }
        case (.network, .network(let rows)):
            if rows != network && (network == nil || !rows.isEmpty) { network = rows }
        default: break
        }
    }

    func icon(for bundlePath: String?) -> NSImage? {
        guard let path = bundlePath, !path.isEmpty else { return nil }
        if let icon = icons[path] { return icon }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }
}

/// Ana pencerenin örnekleri menü çubuğunun ölçüm aralığını değiştirmemeli.
private actor MenuBarSampler {
    private let processes = ProcessSampler()
    private let network = NetworkProcessSampler()

    func sample(_ page: MenuBarConsumers.Page, first: Bool) async -> MenuBarConsumers.Result {
        switch page {
        case .network:
            let rows = await network.sampleApps(forceFreshWindow: first, smoothRates: false)
            let sorted = rows.sorted {
                if $0.activeSpeedBps != $1.activeSpeedBps { return $0.activeSpeedBps > $1.activeSpeedBps }
                if $0.totalCombinedBytes != $1.totalCombinedBytes { return $0.totalCombinedBytes > $1.totalCombinedBytes }
                return $0.id < $1.id
            }
            return .network(Array(sorted.prefix(6)))
        case .cpu, .memory:
            let apps = OptimizationModel.buildRunningAppsMap()
            let grouped = await processes.sampleGrouped(
                runningApps: apps, forceFreshWindow: first, memoryOnly: page == .memory
            )
            let sorted = grouped.filter {
                !$0.isSystemDaemon || $0.cpu >= 1.5 || $0.memoryMB >= 300
            }.sorted {
                if page == .cpu, $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
                if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                return $0.id < $1.id
            }
            return .processes(sorted.prefix(6).map {
                TopConsumer(id: $0.id, name: $0.name,
                            subtitle: $0.helperCount > 1 ? "\($0.helperCount) süreç toplamı" : "",
                            bundlePath: $0.bundlePath,
                            value: page == .cpu ? String(format: "%%%.1f", $0.cpu) : $0.memoryBytes.formattedMemory,
                            highlight: page == .cpu && $0.cpu > 35)
            })
        case .overview, .disk:
            return .processes([])
        }
    }
}
