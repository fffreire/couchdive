import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let couch = Couch()
    private var statusItem: NSStatusItem?
    private var liveItem: NSMenuItem?
    private var hotKey: HotKey?
    private var captionPanel: NSPanel?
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
        couch.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateIcon(); self?.updateCaption() }.store(in: &subscriptions)

        let permissions = Permissions()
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
        let live = menu.addItem(withTitle: "Keep listening", action: #selector(toggleLive), keyEquivalent: "")
        live.target = self
        liveItem = live
        menu.addItem(withTitle: "Tap ⌃⌥Space to switch, or hold it to talk once", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Type instead…", action: #selector(showAsk), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Couchdive", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        return menu
    }

    private func updateIcon() {
        let (symbol, meaning) = couch.isDeaf ? ("mic.slash.fill", "Couchdive, paused while another app uses the microphone")
            : couch.isLive ? ("waveform.circle.fill", "Couchdive, listening") : ("sofa.fill", "Couchdive")
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: meaning)
        statusItem?.button?.toolTip = meaning
        liveItem?.state = couch.isLive ? .on : .off
    }

    @objc private func toggleLive() { couch.toggleLive() }

    private func updateCaption() {
        let panel = captionPanel ?? makeCaptionPanel()
        captionPanel = panel
        // Clicks pass straight through, so its own pointer can never land on it.
        panel.ignoresMouseEvents = !couch.isAwaitingApproval
        hideCaption?.cancel()
        if couch.mood == .idle {
            let work = DispatchWorkItem { panel.orderOut(nil) }
            hideCaption = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (couch.caption.isEmpty ? 0 : 6), execute: work)
            if couch.caption.isEmpty { return }
        }
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - panel.frame.width / 2, y: screen.visibleFrame.minY + 24))
        }
        panel.orderFrontRegardless()
    }

    private func makeCaptionPanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 170), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: CaptionView(couch: couch))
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
