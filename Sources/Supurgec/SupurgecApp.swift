import SwiftUI
import AppKit
import Combine
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    static let showMainNotification = Notification.Name("com.eso.supurgec.showMainWindow")

    private var statusItem: NSStatusItem?
    private let menuBarImages = MenuBarImageCache()
    private let popover = NSPopover()
    private let consumers = MenuBarConsumers()
    private var mainWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var isPrimaryInstance = false

    /// Hem --background argümanını hem de macOS'un oturum açılışında gönderdiği
    /// resmi keyAELaunchedAsLogInItem ('lgit') AppleEvent bayrağını algılar.
    private var launchedSilentlyInBackground: Bool {
        if CommandLine.arguments.contains("--background") {
            return true
        }
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == kAEOpenApplication,
           let prop = event.paramDescriptor(forKeyword: keyAEPropData),
           prop.enumCodeValue == keyAELaunchedAsLogInItem {
            return true
        }
        return false
    }

    /// Geliştirme/test derlemesinin kurulu Süpürgeç ile aynı anda çalışabilmesi için.
    /// Normal kullanımda tek örnek kilidi ve oturum açılışında başlatma devre dışı bırakılır.
    private var runsAsParallelTest: Bool {
        CommandLine.arguments.contains("--parallel-test")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Zaten çalışan bir Süpürgeç örneği varsa ona "ana pencereyi aç" sinyali gönder ve ikincil kopyayı kapat
        if !runsAsParallelTest, let bundleID = Bundle.main.bundleIdentifier {
            let me = ProcessInfo.processInfo.processIdentifier
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier > 0 && $0.processIdentifier != me && !$0.isTerminated }
            if let existing = others.first {
                if !launchedSilentlyInBackground {
                    DistributedNotificationCenter.default().postNotificationName(
                        Self.showMainNotification,
                        object: nil,
                        userInfo: nil,
                        deliverImmediately: true
                    )
                    existing.activate(options: [.activateAllWindows])
                }
                NSApp.terminate(nil)
                return
            }
        }

        isPrimaryInstance = true

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalShowRequest(_:)),
            name: Self.showMainNotification,
            object: nil
        )

        setupMainMenu()

        if !runsAsParallelTest {
            LaunchAtLoginService.initializeIfNeeded()
        }

        setupStatusBarItem()

        if launchedSilentlyInBackground {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showMainWindow()
        }
    }

    @objc private func handleExternalShowRequest(_ note: Notification) {
        showMainWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private var awaitingFanRestore = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard isPrimaryInstance else { return .terminateNow }
        guard !awaitingFanRestore else { return .terminateLater }
        awaitingFanRestore = true
        let force = SystemMonitor.shared.stopFanCommandsForExit()
        let restore = Task {
            let ok = await Shell.restoreAutomaticFans(force: force)
            guard !Task.isCancelled else { return }
            if !ok { NSLog("Süpürgeç: Kapanışta otomatik fan kontrolü doğrulanamadı.") }
            finishTermination(sender)
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard awaitingFanRestore else { return }
            restore.cancel()
            NSLog("Süpürgeç: Fan dönüşü kapanış süresini aştı.")
            finishTermination(sender)
        }
        return .terminateLater
    }

    private func finishTermination(_ sender: NSApplication) {
        guard awaitingFanRestore else { return }
        awaitingFanRestore = false
        sender.reply(toApplicationShouldTerminate: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Spotlight, Finder veya Uygulamalar'dan tıklandığında her zaman gerçek Süpürgeç penceresini aç!
        showMainWindow()
        return true
    }

    // MARK: - Standart macOS Menü Çubuğu (Cmd+Q, Cmd+W, Cmd+C/V/A, Cmd+,)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // 1. Uygulama Menüsü (Süpürgeç)
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        let settingsItem = NSMenuItem(title: "Ayarlar…", action: #selector(openSettingsMenuAction), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())

        let hideItem = NSMenuItem(title: "Süpürgeç'i Gizle", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(hideItem)

        let closeItem = NSMenuItem(title: "Pencereyi Kapat", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(closeItem)
        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Süpürgeç'ten Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.addItem(quitItem)

        // 2. Düzen Menüsü (Arama kutularında Kopyala/Yapıştır/Tümünü Seç kısayolları için)
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Düzen")
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: "Geri Al", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Yinele", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Tümünü Seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettingsMenuAction() {
        showMainWindow(navigatingTo: .settings)
    }

    // MARK: - Ana Pencere Yönetimi (Asla Boş Gri Settings Penceresi Açmaz!)

    func showMainWindow(navigatingTo module: NavModule? = nil) {
        NSApp.setActivationPolicy(.regular)

        if mainWindow == nil {
            let hosting = NSHostingController(rootView: MainWindowView())
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1080, height: 700),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "Süpürgeç"
            win.contentViewController = hosting
            win.delegate = self
            win.isReleasedWhenClosed = false
            win.setFrameAutosaveName("SupurgecMainWindow")
            win.center()
            configureWindowAppearance(win)
            mainWindow = win
        }

        if let win = mainWindow {
            configureWindowAppearance(win)
            win.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)

        if let module {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                NotificationCenter.default.post(name: .navigateToModule, object: module)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === mainWindow else { return }
        mainWindow?.contentViewController = nil
        mainWindow = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func configureWindowAppearance(_ window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbar = nil
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = NSColor(red: 18 / 255, green: 18 / 255, blue: 21 / 255, alpha: 0.95)
    }

    // MARK: - Kişiselleştirilebilir Menü Çubuğu Öğesi

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: MenuBarContent.standardWidth)
        self.statusItem = item

        if let button = item.button {
            button.title = ""
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(togglePopover(_:))
            NotificationCenter.default.publisher(for: NSWindow.didChangeBackingPropertiesNotification)
                .filter { [weak button] in ($0.object as? NSWindow) === button?.window }
                .sink { [weak self] _ in self?.refreshStatusBarAppearance() }
                .store(in: &cancellables)
            button.publisher(for: \.effectiveAppearance, options: [.new])
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshStatusBarAppearance() }
                .store(in: &cancellables)
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentSize = NSSize(width: 384, height: 506)

        refreshStatusBarAppearance()

        // Ölçümler ana iş parçacığında tamamlanır. Menü takibi sırasında da hemen çiz.
        SystemMonitor.shared.menuBarDidUpdate
            .sink { [weak self] _ in
                self?.refreshStatusBarAppearance()
            }
            .store(in: &cancellables)

        MenuBarSettings.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { _ in
                DispatchQueue.main.async {
                    SystemMonitor.shared.applyRefreshIntervalChange()
                    SystemMonitor.shared.updateFull()
                }
            }
            .store(in: &cancellables)
    }

    private func refreshStatusBarAppearance() {
        guard let statusItem, let button = statusItem.button else { return }
        let content = MenuBarSettings.shared.content(monitor: SystemMonitor.shared)
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let image = menuBarImages.image(for: content, dark: dark, scale: scale)
        guard button.image !== image else { return }
        if statusItem.length != image.size.width { statusItem.length = image.size.width }
        button.image = image
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            SystemMonitor.shared.beginInteractiveSession()
            let hc = NSHostingController(
                rootView: MenuBarMonitorView(consumers: consumers) { [weak self] targetModule in
                    self?.popover.performClose(nil)
                    self?.showMainWindow(navigatingTo: targetModule)
                }
            )
            hc.sizingOptions = [.preferredContentSize]
            popover.contentViewController = hc
            popover.contentSize = NSSize(width: 384, height: 506)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverWillClose(_ notification: Notification) {
        consumers.stop()
    }

    func popoverDidClose(_ notification: Notification) {
        consumers.select(.overview)
        popover.contentViewController = nil
        SystemMonitor.shared.endInteractiveSession()
    }
}

@main
enum SupurgecMain {
    static func main() {
        if let exitCode = SMCBridge.handleCLIArgumentsIfPresent(CommandLine.arguments) {
            exit(exitCode)
        }
        guard geteuid() != 0, getuid() != 0 else { exit(64) }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
