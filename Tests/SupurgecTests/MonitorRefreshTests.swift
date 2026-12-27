import AppKit
import Testing
@testable import Supurgec

struct MonitorRefreshTests {
    @Test @MainActor func fastMetricsUseOneSecondRegardlessOfDetailSettings() {
        let selections: [MenuBarSettings.Selection] = [
            .init(), .init(showRAM: false, showNetwork: false),
            .init(showCPU: false, showNetwork: false), .init(showCPU: false, showRAM: false)
        ]
        for selection in selections {
            for interactive in [true, false] {
                for setting in [1.0, 2.0, 5.0] {
                    var cadence = MonitorCadence(selection: selection, interactive: interactive, refreshInterval: setting)
                    let timer = cadence.start {}
                    defer { timer.invalidate() }
                    #expect(timer.timeInterval == 1)
                    #expect(timer.tolerance <= 0.1)
                    let period = Int(interactive ? setting : max(3, setting))
                    for tick in 1...10 {
                        let due = cadence.detailsDue()
                        #expect(due == tick.isMultiple(of: period))
                    }
                }
            }
        }
    }

    @Test func slowMetricsAloneDoNotRequireSecondBySecondPolling() {
        let disk = MenuBarSettings.Selection(showCPU: false, showRAM: false, showNetwork: false, showDisk: true)
        let cadence = MonitorCadence(selection: disk, interactive: false, refreshInterval: 5)
        #expect(cadence.interval == 5)
    }

    @Test func ratesFollowOnlyTheLatestInterval() {
        var session = NetworkSession()
        func sample(_ time: Double, _ input: UInt64, _ output: UInt64) -> (down: Double, up: Double) {
            session.sample(["en0": .init(index: 1, inB: input, outB: output)], at: time)
        }
        let baseline = sample(1, 100, 200)
        #expect(baseline.down == 0 && baseline.up == 0)
        let burst = sample(2, 100_000_100, 10_000_200)
        #expect(burst.down == 100_000_000 && burst.up == 10_000_000)
        let idle = sample(3, 100_000_100, 10_000_200)
        #expect(idle.down == 0 && idle.up == 0)
        let small = sample(3.5, 100_000_101, 10_000_202)
        #expect(small.down == 2 && small.up == 4)
        let late = sample(4.75, 100_001_351, 10_000_702)
        #expect(late.down == 1000 && late.up == 400)
        #expect(session.received == 100_001_251 && session.sent == 10_000_502)
    }

    @Test func counterResetsAndInterfaceChangesDoNotCreateSpikes() {
        var session = NetworkSession()
        _ = session.sample(["en0": .init(index: 2, inB: 100, outB: 200)], at: 1)
        _ = session.sample(["en0": .init(index: 2, inB: 110, outB: 210)], at: 1)
        let reset = session.sample(["en0": .init(index: 2, inB: 5, outB: 230)], at: 2)
        #expect(reset.down == 0 && reset.up == 30)
        let replaced = session.sample(["en0": .init(index: 3, inB: 5000, outB: 6000)], at: 3)
        #expect(replaced.down == 0 && replaced.up == 0)
    }

    @Test @MainActor func imageIsReusedUntilDisplayedValuesOrThemeChange() {
        let cache = MenuBarImageCache()
        func image(_ up: Double, _ down: Double, cpu: String = "%9", ram: String = "9.9G", dark: Bool = true) -> NSImage {
            let content = MenuBarContent(symbol: nil, metrics: [
                .cpu(cpu), .ram(ram), .rates(upload: up * 1_048_576, download: down * 1_048_576)
            ])
            return cache.image(for: content, dark: dark, scale: 2)
        }
        let first = image(0, 5.3)
        #expect(first === image(0.0005, 5.31))
        let upload = image(0.1, 5.31)
        #expect(upload !== first)
        let download = image(0.1, 97)
        #expect(download !== upload)
        let cpu = image(0.1, 97, cpu: "%10")
        #expect(cpu !== download)
        let ram = image(0.1, 97, cpu: "%10", ram: "10.4G")
        #expect(ram !== cpu)
        #expect(ram !== image(0.1, 97, cpu: "%10", ram: "10.4G", dark: false))
    }
}
