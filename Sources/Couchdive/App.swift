import AppKit
import Combine
import CouchdiveCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let couch = Couch()
    private var statusItem: NSStatusItem?
    private var liveItem: NSMenuItem?
    private var shortcutItem: NSMenuItem?
    private lazy var keys = ShortcutKeys(onPress: { [couch] in couch.holdToTalk() }, onRelease: { [couch] in couch.releaseToTalk() })
    private var barPanel: NSPanel?
    private let side = BarSide()
    private var dragEnd: Task<Void, Never>?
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
        keys.start()
        keys.$shortcut.sink { [weak self] in self?.shortcutItem?.title = "\($0.label) turns it on and off" }.store(in: &subscriptions)
        couch.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateIcon(); self?.updateBar() }.store(in: &subscriptions)

        updateBar()
        couch.startListening()
        let permissions = Permissions()
        trace.notice("permissions: accessibility \(permissions.accessibility), screen \(permissions.screen), voice \(permissions.voice)")
        if !permissions.accessibility || !permissions.screen || !permissions.voice { showSettings() }
        if let problem = keys.problem {
            let alert = NSAlert()
            alert.messageText = "The shortcut doesn't work"
            alert.informativeText = "\(problem) You can do that in Settings."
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
        shortcutItem = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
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
        // Clicks pass through while it borrows the pointer, so it can never press the bar itself.
        panel.ignoresMouseEvents = couch.isBorrowing
        hideCaption?.cancel()
        if couch.mood == .idle, !couch.caption.isEmpty {
            let work = DispatchWorkItem { [couch] in couch.clearCaption() }
            hideCaption = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        }
        if let size = panel.contentView?.fittingSize, size != panel.frame.size { place(panel, size: size, center: nil) }
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel, size: CGSize, center: CGPoint?) {
        guard let screen = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let old = panel.frame
        let bottom = center.map { $0.y - size.height / 2 } ?? old.minY
        let frame = BarPlacement.frame(size: size, edge: side.edge, center: center ?? CGPoint(x: old.midX, y: old.midY), bottom: bottom, screen: screen)
        panel.setFrame(frame, display: true)
    }

    /// Waits for the mouse button to come up, then turns the bar if it was dropped on or pulled off a side.
    private func barMoved() {
        guard NSEvent.pressedMouseButtons != 0, dragEnd == nil else { return }
        dragEnd = Task { [weak self] in
            while NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(30)) }
            guard let self, let panel = barPanel else { return }
            dragEnd = nil
            let pointer = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? panel.screen else { return }
            side.edge = BarPlacement.edge(bar: panel.frame, pointer: pointer, screen: screen.visibleFrame)
            // SwiftUI needs a moment to lay out the other shape.
            DispatchQueue.main.async {
                panel.setFrameOrigin(NSPoint(x: pointer.x - 20, y: pointer.y - 20))
                self.place(panel, size: panel.contentView?.fittingSize ?? panel.frame.size, center: pointer)
            }
        }
    }

    private func makeBar() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 50), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: BarView(couch: couch, side: side) { [weak self] in self?.showSettings() })
        if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 190, y: screen.visibleFrame.minY + 16))
        }
        panel.setFrameUsingName("bar")
        panel.setFrameAutosaveName("bar")
        // A monitor may have been unplugged since.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { panel.center() }
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
            .sink { [weak self] _ in self?.barMoved() }.store(in: &subscriptions)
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
            let view = SettingsView(keys: keys) { speaker.stop(); speaker.say("Hi, I'm Couchdive. You sit, I click.") }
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
    @MainActor static func main() {
        let app = NSApplication.shared
        if let command = CommandLine.arguments.dropFirst().first, command.hasPrefix("--") {
            app.setActivationPolicy(.accessory)
            Task { exit(await Checks.run(command, Array(CommandLine.arguments.dropFirst(2)))) }
            return app.run()
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
