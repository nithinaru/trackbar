import SwiftUI
import Carbon.HIToolbox

@main
enum Main {
    @MainActor static func main() {
        let a = CommandLine.arguments
        if a.contains("--devices") { exit(Trackpad.reportDevices() ? 0 : 1) }
        if a.contains("--check") { exit(Check.run() ? 0 : 1) }
        if let i = a.firstIndex(of: "--shot"), a.count > i + 1 { Shot.run(a[i + 1], a.count > i + 2 ? a[i + 2] : "finder") }
        if a.contains("--demo") { Demo.run() }
        TrackbarApp.main()
    }
}

struct TrackbarApp: App {
    static let icon = "rectangle.topthird.inset.filled"
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        MenuBarExtra("Trackbar", systemImage: TrackbarApp.icon) {
            SettingsView(film: delegate.film, help: { delegate.welcome.open() }, seen: { delegate.welcome.unpoint() })
        }
            .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    lazy var film = Film(model)
    lazy var welcome = Welcome(model)
    private var stuck = false   // wrong folder or no trackpad, nothing else to do
    private var panel: Panel?
    private var setup: NSWindow?
    private var away = false

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // two of us would fight over the cursor
        if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 { return NSApp.terminate(nil) }
        // straight off the disk image macOS runs a throwaway copy, and Accessibility won't stick to that
        let home = Bundle.main.bundlePath
        if home.hasPrefix("/Volumes/") || home.contains("/AppTranslocation/") { stuck = true; return ask(.move) }
        let pad = Trackpad.shared
        guard pad.open(disabled: Settings.shared.disabledPads) else { stuck = true; return ask(.trackpad) }
        Settings.shared.pads = pad.devices
        Settings.shared.hapticPads = Motor.shared.open(pad.devices, disabled: Settings.shared.disabledPads)

        let p = Panel(BarView(m: model).padding(.bottom, 16), size: CGSize(width: AppBar.size.width + 80, height: 140))
        panel = p
        model.onShow = { p.present($0) }

        Settings.shared.changed = { [weak self] in self?.follow() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.follow() }
        Settings.shared.apply()
        Cover.arrived = { [model] in if model.visible { model.refresh() } }
        naps()

        f1()
        begin()
        // --welcome menu, to jump to a page
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--welcome") {
            let page = a.count > i + 1 ? ["access": Welcome.Step.access, "play": .play, "menu": .menu][a[i + 1]] : nil
            DispatchQueue.main.async { self.welcome.open(page ?? .hello) }
        } else if !Settings.shared.welcomed { DispatchQueue.main.async { self.welcome.open() } }
    }

    // opened again while it's already running. say hi instead of looking broken
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if welcome.isOpen { welcome.front() }
        else if stuck { setup?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
        else if !Settings.shared.ready { ask(.access) }
        else { welcome.open(.menu) }
        return false
    }

    // the bar follows whatever app's in front
    private func follow() {
        let bar = away ? nil : AppBar.for(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, off: Settings.shared.off)
        if let bar { model.use(bar) }
        let edge = bar == nil ? 2 : Float(1 - Settings.shared.strip)   // 2 = no strip at all
        Trackpad.shared.lock.with { Trackpad.shared.strip.edge = edge }
        if bar == nil { model.letGo() }
    }

    // no strip on the lock screen, or while someone else is logged in
    private func naps() {
        func on(_ c: NotificationCenter, _ n: String, _ gone: Bool) {
            c.addObserver(forName: .init(n), object: nil, queue: .main) { [weak self] _ in self?.away = gone; self?.follow() }
        }
        let ws = NSWorkspace.shared.notificationCenter, all = DistributedNotificationCenter.default()
        on(all, "com.apple.screenIsLocked", true); on(all, "com.apple.screenIsUnlocked", false)
        on(ws, NSWorkspace.sessionDidResignActiveNotification.rawValue, true); on(ws, NSWorkspace.sessionDidBecomeActiveNotification.rawValue, false)
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [model] _ in model.letGo() }
    }

    // nothing listens to the strip until the cursor hold works, or you'd be clicking stuff under it
    private func begin() {
        guard CursorHold.shared.start() else {
            // the welcome asks for it itself
            if welcome.isOpen { welcome.go(.access) } else { ask(.access, quietly: !Settings.shared.welcomed) }
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                guard AXIsProcessTrusted(), CursorHold.shared.start() else { return }
                t.invalidate()
                self?.setup?.close()
                self?.listen()
                self?.welcome.allowed()
            }
            return
        }
        listen()
    }

    private func listen() {
        Settings.shared.ready = true
        Trackpad.shared.onEvent = { [model] e, t, id in
            if let id { Motor.shared.select(id) }
            model.handle(e, t)
        }
        CursorHold.shared.onPress = { [model] in model.press() }
        CursorHold.shared.onLost = { [weak self] in
            Trackpad.shared.onEvent = nil
            Settings.shared.ready = false
            self?.model.letGo()
            self?.begin()
        }
        // macOS doesn't always say when the switch gets turned off
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { t in
            guard !AXIsProcessTrusted() else { return }
            t.invalidate()
            CursorHold.shared.stop()
        }
    }

    private func ask(_ need: SetupView.Need, quietly: Bool = false) {
        // this also gets us into the Accessibility list
        if need == .access { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): false] as CFDictionary) }
        if quietly { return }
        setup?.close()
        let w = NSWindow(contentViewController: NSHostingController(rootView: SetupView(need: need)))
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.title = "Trackbar"
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.setContentSize(w.contentViewController!.view.fittingSize)
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        setup = w
    }

    // F1 anywhere (fn+F1 if yours is the brightness key)
    private func f1() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            let d = Unmanaged<AppDelegate>.fromOpaque(me!).takeUnretainedValue()
            d.film.on.toggle()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(kVK_F1), 0, EventHotKeyID(signature: 0x54_52_4B_42, id: 1), GetApplicationEventTarget(), 0, &ref)
    }
}
