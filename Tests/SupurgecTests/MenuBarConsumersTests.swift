import Combine
import Foundation
import Testing
@testable import Supurgec

@MainActor
struct MenuBarConsumersTests {
    typealias Page = MenuBarConsumers.Page

    private final class Probe {
        var pages: [Page] = []
        var first: [Bool] = []
        var active = 0
        var peak = 0
        var cancelled = 0
        var pause: Duration = .milliseconds(25)
        var empty = false

        @MainActor func sample(_ page: Page, _ initial: Bool) async -> MenuBarConsumers.Result {
            pages.append(page)
            first.append(initial)
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            do { try await Task.sleep(for: pause) } catch { cancelled += 1 }
            // İptalden sonra bile sonuç döndürerek geç kalan ölçümü taklit et.
            if page == .network { return .network([]) }
            let row = TopConsumer(id: "app", name: "Test", subtitle: "", bundlePath: nil,
                                  value: "1", highlight: false)
            return .processes(empty ? [] : [row])
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    @Test func liveIntervalsAndAutomaticRefresh() async throws {
        #expect(Page.cpu.interval == .seconds(2))
        #expect(Page.memory.interval == .milliseconds(2500))
        #expect(Page.network.interval == .seconds(2))
        #expect(Page.overview.interval == nil)
        #expect(Page.disk.interval == nil)
        let probe = Probe()
        let model = MenuBarConsumers { await probe.sample($0, $1) }
        defer { model.stop() }
        model.select(.network)
        try await waitUntil { probe.pages.count == 2 }
        #expect(probe.pages == [.network, .network])
        #expect(probe.first == [true, false])
        #expect(probe.peak == 1)
    }

    @Test func switchingBackAndClosingCancelInflightSamples() async throws {
        let probe = Probe()
        probe.pause = .seconds(10)
        let model = MenuBarConsumers { await probe.sample($0, $1) }
        defer { model.stop() }
        model.select(.cpu)
        try await waitUntil { probe.active == 1 }
        model.select(.memory)
        try await waitUntil { probe.pages.count == 2 }
        model.select(.overview)
        try await waitUntil { probe.active == 0 }
        model.refresh()
        model.select(.disk)
        model.select(.network)
        try await waitUntil { probe.active == 1 }
        model.stop()
        model.refresh()
        try await waitUntil { probe.active == 0 }
        #expect(probe.pages == [.cpu, .memory, .network])
        #expect(probe.cancelled == 3)
        #expect(probe.peak == 1)
        #expect(model.cpu == nil && model.memory == nil && model.network == nil)
    }

    @Test func manualRequestsCoalesceAndPreserveUnchangedRows() async throws {
        let probe = Probe()
        let model = MenuBarConsumers { await probe.sample($0, $1) }
        defer { model.stop() }
        var updates = 0
        let observer = model.$memory.dropFirst().sink { _ in updates += 1 }
        defer { observer.cancel() }
        model.select(.memory)
        try await waitUntil { probe.active == 1 }
        for _ in 0..<5 { model.refresh() }
        try await waitUntil { probe.pages.count >= 2 && probe.active == 0 }
        #expect(probe.pages.count == 2)
        #expect(updates == 1)
        probe.empty = true
        model.refresh()
        try await waitUntil { probe.pages.count == 3 && probe.active == 0 }
        #expect(probe.peak == 1)
        #expect(updates == 1)
        #expect(model.memory?.first?.id == "app")
        #expect(model.cpu == nil && model.network == nil)
    }

    @Test func networkReadsFreshCountersAndStopsShowingFinishedTransfers() async throws {
        actor Counters {
            var reads = 0
            func next() -> String {
                reads += 1
                return "Test.2147483646,\(reads == 1 ? 10 : 5010),\(reads == 1 ? 0 : 2500),"
            }
        }
        let counters = Counters()
        let sampler = NetworkProcessSampler { await counters.next() }
        let burst = await sampler.sampleApps(runningApps: [], forceFreshWindow: true, smoothRates: false)
        let first = try #require(burst.first)
        #expect(first.downloadBps > 0 && first.uploadBps > 0)
        try await Task.sleep(for: .milliseconds(850))
        let idle = await sampler.sampleApps(runningApps: [], forceFreshWindow: false, smoothRates: false)
        let second = try #require(idle.first)
        #expect(second.id == first.id)
        #expect(second.downloadBps == 0 && second.uploadBps == 0)
        #expect(await counters.reads == 3)
    }
}
