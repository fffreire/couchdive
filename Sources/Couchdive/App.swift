import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let couch = Couch()
    private var statusItem: NSStatusItem?
    private var liveItem: NSMenuItem?
    private var hotKey: HotKey?
    private var barPanel: NSPanel?
    private var askPanel: NSPanel?
    private var settingsWindow: NSWindow?
    private var subscriptions: Set<AnyCancellable> = []
    private var hideCaption: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sofa.fill", accessibilityDescription: "Couchdive")
        item.menu = menu()
        statusItem = item
        updateIcon()
        hotKey = HotKey(onPress: { [couch] in couch.holdToTalk() }, onRelease: { [couch] in couch.releaseToTalk() })
        couch.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateIcon(); self?.updateBar() }.store(in: &subscriptions)

        updateBar()
        couch.startListening()
        let permissions = Permissions()
        trace.notice("permissions: accessibility \(permissions.accessibility), screen \(permissions.screen), voice \(permissions.voice)")
        if !permissions.accessibility || !permissions.screen || !permissions.voice { showSettings() }
        if hotKey == nil {
            let alert = NSAlert()
            alert.messageText = "Another app is using ⌃⌥Space"
            alert.informativeText = "Close that app and reopen Couchdive, or type your requests from the menu bar."
            alert.runModal()
        }
    }

    /// Opening the app again shows Settings, in case the notch hides the menu bar icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        let live = menu.addItem(withTitle: "Listening", action: #selector(toggleLive), keyEquivalent: "")
        live.target = self
        liveItem = live
        menu.addItem(withTitle: "⌃⌥Space turns it on and off", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Type instead…", action: #selector(showAsk), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Couchdive", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        return menu
    }

    private func updateIcon() {
        let (symbol, meaning) = couch.pausedFor != nil ? ("mic.slash.fill", "Couchdive, paused while another app uses the microphone")
            : couch.isLive ? ("waveform.circle.fill", "Couchdive, listening") : ("sofa.fill", "Couchdive")
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: meaning)
        statusItem?.button?.toolTip = meaning
        liveItem?.state = couch.isLive ? .on : .off
    }

    @objc private func toggleLive() { couch.toggleLive() }

    private func updateBar() {
        let panel = barPanel ?? makeBar()
        barPanel = panel
        // Clicks pass through while it works, so its own pointer can never press the bar.
        panel.ignoresMouseEvents = couch.mood == .working
        hideCaption?.cancel()
        if couch.mood == .idle, !couch.caption.isEmpty {
            let work = DispatchWorkItem { [couch] in couch.clearCaption() }
            hideCaption = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        }
        if let view = panel.contentView {
            // Grows upwards and stays where the person dragged it.
            let size = view.fittingSize, old = panel.frame
            if size != old.size {
                var frame = NSRect(x: old.midX - size.width / 2, y: old.minY, width: size.width, height: size.height)
                // Parked near the top, it grows downwards instead of off the screen.
                if let top = panel.screen?.visibleFrame.maxY, frame.maxY > top { frame.origin.y = top - frame.height }
                panel.setFrame(frame, display: true)
            }
        }
        panel.orderFrontRegardless()
    }

    private func makeBar() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 50), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: BarView(couch: couch) { [weak self] in self?.showSettings() })
        if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 190, y: screen.visibleFrame.minY + 16))
        }
        panel.setFrameUsingName("bar")
        panel.setFrameAutosaveName("bar")
        // A monitor may have been unplugged since.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { panel.center() }
        return panel
    }

    @objc private func stop() { couch.stop() }

    @objc private func showAsk() {
        let panel = askPanel ?? {
            let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.contentViewController = NSHostingController(rootView: AskView { [weak self] request in self?.submit(request) })
            return panel
        }()
        askPanel = panel
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func submit(_ request: String) {
        askPanel?.orderOut(nil)
        // Hands the front spot back to the app the person was using.
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [couch] in
            NSApp.unhideWithoutActivation()
            couch.ask(request)
        }
    }

    @objc private func showSettings() {
        let window = settingsWindow ?? {
            let speaker = Speaker()
            let view = SettingsView { speaker.stop(); speaker.say("Hi, I'm Couchdive. You sit, I click.") }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Couchdive"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            return window
        }()
        settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

@main
enum Main {
    @MainActor static func main() async {
        if let command = CommandLine.arguments.dropFirst().first, command.hasPrefix("--") {
            exit(await Checks.run(command, Array(CommandLine.arguments.dropFirst(2))))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
