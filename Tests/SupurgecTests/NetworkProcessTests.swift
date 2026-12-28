import Foundation
import os
import Testing
@testable import Supurgec

struct NetworkProcessTests {
    typealias App = OptimizationModel.RunningAppMeta
    typealias Row = NetworkProcessSampler.Row
    typealias Info = ProcessIdentity.Info
    let brave = "/Applications/Brave Browser.app"
    let chat = "/Applications/ChatGPT.app"

    var apps: [App] {
        [App(pid: 10, name: "Brave Browser", bundlePath: brave, bundleID: nil),
         App(pid: 20, name: "ChatGPT", bundlePath: chat, bundleID: nil)]
    }

    @Test func nestedHelpersUseOutermostApplicationAndIcon() async throws {
        let paths: [pid_t: String] = [
            10: brave + "/Contents/MacOS/Brave Browser",
            11: brave + "/Contents/Frameworks/Helpers/Brave Browser Helper (Network).app/Contents/MacOS/Network",
            12: brave + "/Contents/Frameworks/Helpers/Brave Browser Helper (Renderer).app/Contents/MacOS/Renderer",
            21: chat + "/Contents/Frameworks/ChatGPT Helper.app/Contents/MacOS/ChatGPT Helper",
            30: "/usr/sbin/mDNSResponder",
            31: "/usr/libexec/rapportd",
            32: "/System/Library/PrivateFrameworks/ApplePushService.framework/apsd"
        ]
        let resolver = NetworkProcessResolver(info: { _ in
            Info(uid: 501, parent: 1, seconds: 100, microseconds: 0)
        }, executable: { paths[$0] })
        let sampler = NetworkProcessSampler(resolver: resolver) {
            """
            ,bytes_in,bytes_out,
            Brave Browser.10,100,50,
            Brave Browser H.11,1500,900,
            Brave Browser H.12,400,50,
            ChatGPT Helper.21,250,30,
            mDNSResponder.30,2,0,
            rapportd.31,5,10,
            apsd.32,1,1,
            """
        }
        let rows = await sampler.sampleApps(runningApps: apps, forceFreshWindow: true, smoothRates: false)
        #expect(rows.count == 5)
        let browser = try #require(rows.first { $0.name == "Brave Browser" })
        #expect(browser.bundlePath == brave)
        #expect(browser.pidCount == 3)
        #expect(browser.totalInBytes == 2000 && browser.totalOutBytes == 1000)
        #expect(rows.first { $0.name == "ChatGPT" }?.bundlePath == chat)
        let daemons = rows.filter { $0.bundlePath == nil && $0.isSystemService }
        #expect(Set(daemons.map(\.name)) == ["mDNSResponder", "rapportd", "apsd"])
    }

    @Test func externalWebContentAndTruncatedHelperUseKnownOwnersOnly() {
        var resolver = NetworkProcessResolver(info: { pid in
            Info(uid: 501, parent: pid == 41 ? 42 : (pid == 42 ? 20 : 1), seconds: 1, microseconds: 0)
        }, executable: { pid in
            pid == 41 ? "/System/Library/Frameworks/WebKit.framework/com.apple.WebKit.WebContent" : nil
        })
        #expect(resolver.resolve(41, name: "com.apple.WebKi", apps: apps).bundlePath == chat)
        #expect(resolver.resolve(51, name: "Brave Browser H", apps: apps).bundlePath == brave)
        #expect(resolver.resolve(52, name: "ChatGPT Helper", apps: apps).bundlePath == chat)
        #expect(resolver.resolve(53, name: "GPU", apps: apps).bundlePath == nil)
        let copy = App(pid: 54, name: "Brave Browser", bundlePath: "/tmp/Brave Browser.app", bundleID: nil)
        #expect(resolver.resolve(55, name: "Brave Browser H", apps: apps + [copy]).bundlePath == nil)
    }

    @Test func perPIDRatesSurviveExitArrivalReuseAndCounterReset() async throws {
        func row(_ process: String, _ input: UInt64, _ output: UInt64) -> Row {
            Row(owner: .init(processKey: process, name: "Brave Browser", bundlePath: brave, isSystem: false),
                bytesIn: input, bytesOut: output)
        }
        let before: [pid_t: Row] = [
            10: row("main", 100, 100), 11: row("renderer", 40, 80),
            12: row("leaving", 2_000_000, 800_000), 13: row("old", 100, 100),
            14: row("reset", 200, 100)
        ]
        let after: [pid_t: Row] = [
            10: row("main", 300, 150), 11: row("renderer", 140, 100),
            13: row("new", 900_000, 400_000), 14: row("reset", 10, 130),
            15: row("arriving", 800_000, 300_000)
        ]
        let sampler = NetworkProcessSampler()
        let result = await sampler.grouped(start: before, end: after, elapsed: 2, smoothRates: false)
        #expect(result.count == 1)
        let browser = try #require(result.first)
        #expect(browser.pidCount == 5)
        #expect(browser.downloadBps == 150 && browser.uploadBps == 50)
        #expect(browser.totalInBytes == 1_700_450 && browser.totalOutBytes == 700_380)
    }

    @Test func cacheChecksProcessStartAndEvictsMissingPIDs() {
        let state = OSAllocatedUnfairLock(initialState: (generation: UInt64(1), reads: 0))
        var resolver = NetworkProcessResolver(info: { _ in
            Info(uid: 501, parent: 1, seconds: 10, microseconds: state.withLock { $0.generation })
        }, executable: { _ in
            state.withLock {
                $0.reads += 1
                return ($0.generation == 1 ? brave : chat) + "/Contents/MacOS/Helper"
            }
        })
        let first = resolver.resolve(11, name: "Helper", apps: apps)
        #expect(resolver.resolve(11, name: "Helper", apps: apps).bundlePath == brave)
        #expect(state.withLock { $0.reads } == 1)
        state.withLock { $0.generation += 1 }
        let replacement = resolver.resolve(11, name: "Helper", apps: apps)
        #expect(replacement.processKey != first.processKey)
        #expect(replacement.bundlePath == chat)
        resolver.retainOnly([])
        _ = resolver.resolve(11, name: "Helper", apps: apps)
        #expect(state.withLock { $0.reads } == 3)
    }
}
