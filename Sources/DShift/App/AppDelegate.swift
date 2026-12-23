import AppKit
import ApplicationServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var sidebar: SidebarController!
    private var shiftMonitor: DoubleShiftMonitor!
    private var appshotMonitor: ModifierChordMonitor!
    private var statusItem: NSStatusItem!
    private var pilot: PilotController!
    private var pilotMonitor: DoubleTapMonitor!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if !AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary) {
            print("Grant Accessibility access (System Settings > Privacy & Security > Accessibility), then relaunch.")
        }

        sidebar = SidebarController()
        shiftMonitor = DoubleShiftMonitor { [weak self] in self?.sidebar.toggle() }
        shiftMonitor.start()
        appshotMonitor = ModifierChordMonitor { [weak self] in
            Task { await self?.sidebar.appshot() }
        }
        appshotMonitor.start()
        pilot = PilotController()
        pilotMonitor = DoubleTapMonitor(marker: PilotHands.eventMarker) { [weak self] in self?.pilot.toggle() }
        pilotMonitor.start()
        setUpStatusItem()
        setUpEditMenu()
    }

    /// Launching D-Shift again while it runs opens the sidebar instead of starting a second copy.
    func showSidebar() {
        sidebar?.show()
    }

    /// Finder, Spotlight, and `open` reactivate the running app rather than launching it again.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSidebar()
        return false
    }

    /// Accessory apps get no menu bar, and without an Edit menu Cmd+C/X/A have nothing to route to, so text
    /// selected in replies couldn't be copied. The menu is never visible; it only supplies the key equivalents.
    private func setUpEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        // The chat input handles Cmd+V before the menu does, so it can attach copied images. This one serves the key fields.
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem())  // app menu slot
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// Don't leave a Codex computer-use run behind when D-Shift quits mid-task.
    func applicationWillTerminate(_ notification: Notification) {
        pilot?.shutDown()
        ChatArchive.flush()
        CodexProcessTree.shutDownAll()
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "shift", accessibilityDescription: AppVariant.current.displayName)
        if AppVariant.current.isDev { statusItem.button?.title = "Dev" }
        let menu = NSMenu()
        menu.addItem(withTitle: "Toggle Sidebar (Shift Shift)", action: #selector(toggleSidebar), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "Toggle Pilot (Option Option)", action: #selector(togglePilot), keyEquivalent: "")
            .target = self
        menu.addItem(pilotOptions())
        menu.addItem(withTitle: "Open Memory Folder", action: #selector(openMemory), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Feedback Folder", action: #selector(openFeedback), keyEquivalent: "").target =
            self
        menu.addItem(withTitle: "Change API Key...", action: #selector(changeAPIKey), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Set OpenAI API Key...", action: #selector(setOpenAIKey), keyEquivalent: "").target =
            self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit \(AppVariant.current.displayName)", action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        statusItem.menu = menu
    }

    private func pilotOptions() -> NSMenuItem {
        let options = NSMenu()
        options.delegate = self
        let item = NSMenuItem(title: "Pilot Options", action: nil, keyEquivalent: "")
        item.submenu = options
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let speaks = menu.addItem(
            withTitle: "Speak Replies", action: #selector(toggleSpokenReplies), keyEquivalent: "")
        speaks.target = self
        speaks.state = PilotSpeaker.isEnabled ? .on : .off
        menu.addItem(.separator())
        for model in PilotModels.all {
            let item = menu.addItem(withTitle: model.title, action: #selector(selectPilotModel), keyEquivalent: "")
            item.target = self
            item.representedObject = model.id
            item.state = model.id == pilot.model.id ? .on : .off
        }
    }

    @objc private func toggleSpokenReplies() {
        UserDefaults.standard.set(!PilotSpeaker.isEnabled, forKey: PilotSpeaker.enabledKey)
    }

    @objc private func selectPilotModel(_ sender: NSMenuItem) {
        guard let model = PilotModels.all.first(where: { $0.id == sender.representedObject as? String }) else { return }
        pilot.select(model)
    }

    @objc private func toggleSidebar() { sidebar.toggle() }
    @objc private func togglePilot() { pilot.toggle() }
    @objc private func openMemory() { NSWorkspace.shared.open(Storage.memoryDir) }
    @objc private func openFeedback() { NSWorkspace.shared.open(Feedback.dir) }

    @objc private func changeAPIKey() {
        APIKeyStore.shared.reset()
        sidebar.reveal()
    }

    /// Optional key for on-screen graphics. Saved to the keychain; an empty field removes it.
    @objc private func setOpenAIKey() {
        let alert = NSAlert()
        alert.messageText = "OpenAI API Key"
        alert.informativeText =
            "Used for Pilot mode, its voice input, drawings and 3D models. Drawing over an app sends OpenAI that window's text and a screenshot. Leave empty to remove."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            Keychain.delete("OPENAI_API_KEY")
        } else {
            Keychain.save(key, for: "OPENAI_API_KEY")
        }
        // The alert took the keyboard; hand it to the chat.
        sidebar.show()
    }
}
