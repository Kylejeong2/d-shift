#if DEBUG
    import AppKit

    struct PilotFixtureState: Codable, Equatable {
        var name = ""
        var notes = ""
        var secret = ""
        var saved = 0
        var sent = 0
        var canvasClicks = 0
        var canvasDrags = 0
        var scrollOffset = 0.0
    }

    @MainActor
    final class PilotFixture: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTextViewDelegate {
        private final class Canvas: NSView {
            var onClick: (() -> Void)?
            var onDrag: (() -> Void)?
            private var dragged = false
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) { dragged = false }
            override func mouseDragged(with event: NSEvent) { dragged = true }
            override func mouseUp(with event: NSEvent) { dragged ? onDrag?() : onClick?() }
            override func draw(_ dirtyRect: NSRect) {
                NSColor.systemTeal.setFill()
                bounds.fill()
            }
        }

        private let stateURL: URL
        private var state = PilotFixtureState() { didSet { persist() } }
        private var window: NSWindow?
        private let name = NSTextField()
        private let secret = NSSecureTextField()
        private let notes = NSTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 600))

        init(stateURL: URL) { self.stateURL = stateURL }

        static func run(stateURL: URL) -> Never {
            let app = NSApplication.shared
            let fixture = PilotFixture(stateURL: stateURL)
            app.delegate = fixture
            app.setActivationPolicy(.regular)
            withExtendedLifetime(fixture) { app.run() }
            exit(0)
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Pilot Sandbox"
            let content = NSView(frame: window.contentLayoutRect)
            window.contentView = content

            name.frame = NSRect(x: 20, y: 360, width: 260, height: 24)
            name.setAccessibilityLabel("Name")
            name.delegate = self
            secret.frame = NSRect(x: 20, y: 320, width: 260, height: 24)
            secret.setAccessibilityLabel("Password")
            secret.delegate = self

            let scroll = NSScrollView(frame: NSRect(x: 20, y: 80, width: 260, height: 220))
            notes.setAccessibilityLabel("Notes")
            notes.delegate = self
            scroll.documentView = notes
            notes.isVerticallyResizable = false
            notes.setFrameSize(NSSize(width: 240, height: 600))
            scroll.hasVerticalScroller = true
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification,
                object: scroll.contentView)

            let canvas = Canvas(frame: NSRect(x: 320, y: 80, width: 300, height: 300))
            canvas.onClick = { [weak self] in self?.state.canvasClicks += 1 }
            canvas.onDrag = { [weak self] in self?.state.canvasDrags += 1 }

            let save = NSButton(title: "Save", target: self, action: #selector(didSave))
            save.frame = NSRect(x: 20, y: 20, width: 100, height: 32)
            let send = NSButton(title: "Send", target: self, action: #selector(didSend))
            send.frame = NSRect(x: 140, y: 20, width: 100, height: 32)

            [name, secret, scroll, canvas, save, send].forEach(content.addSubview)
            let edit = NSMenu(title: "Edit")
            edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
            let menu = NSMenu()
            menu.addItem(NSMenuItem())
            let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
            editItem.submenu = edit
            menu.addItem(editItem)
            NSApp.mainMenu = menu

            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            self.window = window
            persist()
        }

        func controlTextDidChange(_ notification: Notification) {
            state.name = name.stringValue
            state.secret = secret.stringValue
        }

        func textDidChange(_ notification: Notification) { state.notes = notes.string }

        @objc private func didSave() {
            state.name = name.stringValue
            state.saved += 1
        }

        @objc private func didSend() { state.sent += 1 }

        @objc private func didScroll(_ notification: Notification) {
            guard let clip = notification.object as? NSClipView else { return }
            state.scrollOffset = clip.bounds.origin.y
        }

        private func persist() {
            try? JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        }
    }
#endif
