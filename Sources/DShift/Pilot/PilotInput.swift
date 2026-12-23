import AppKit
import Carbon.HIToolbox

struct PilotKeyCombo: Equatable {
    let key: String
    let keyCode: CGKeyCode
    let flags: CGEventFlags

    private static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "meta": .maskCommand,
        "ctrl": .maskControl, "control": .maskControl,
        "alt": .maskAlternate, "opt": .maskAlternate, "option": .maskAlternate,
        "shift": .maskShift, "fn": .maskSecondaryFn,
    ]
    private static let aliases = [
        "enter": "return", "esc": "escape", "backspace": "delete", "del": "delete", "spacebar": "space",
        "pgup": "pageup", "pgdn": "pagedown", "pgdown": "pagedown", "arrowleft": "left", "arrowright": "right",
        "arrowup": "up", "arrowdown": "down", "minus": "-",
    ]
    private static let shifted = [
        "+": "=", "plus": "=", "?": "/", "_": "-", ":": ";", "\"": "'", "<": ",", ">": ".", "{": "[", "}": "]",
        "|": "\\", "~": "`", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8",
        "(": "9", ")": "0",
    ]
    private static let codes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
        "\\": kVK_ANSI_Backslash, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma,
        ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "`": kVK_ANSI_Grave,
        "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete,
        "forwarddelete": kVK_ForwardDelete, "escape": kVK_Escape,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]

    init(_ text: String) throws {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var tokens: [String]
        if body == "+" || body.hasSuffix("++") {
            tokens = body.dropLast().split(separator: "+").map(String.init) + ["+"]
        } else {
            tokens = body.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        }
        tokens = tokens.map { $0.trimmingCharacters(in: .whitespaces) }

        var name = tokens.removeLast()
        if name.count > 1 { name = name.replacingOccurrences(of: "_", with: "") }
        var flags: CGEventFlags = []
        for token in tokens {
            guard let flag = Self.modifiers[token] else {
                throw PilotError.invalidAction("unknown modifier \"\(token)\"")
            }
            flags.insert(flag)
        }
        if let base = Self.shifted[name] {
            name = base
            flags.insert(.maskShift)
        }
        name = Self.aliases[name] ?? name
        guard let code = Self.codes[name] else { throw PilotError.invalidAction("unknown key \"\(name)\"") }
        key = name
        keyCode = CGKeyCode(code)
        self.flags = flags
    }
}

@MainActor
enum PilotHands {
    enum Keystroke: Equatable {
        case text(String)
        case key(String)
    }

    nonisolated static let eventMarker: Int64 = 0x44_5350_494C_4F54
    nonisolated static let maxChunkUnits = 20
    private static let pause = Duration.milliseconds(8)
    private static let arrows: Set<String> = ["left", "right", "up", "down"]

    static func click(at point: CGPoint, count: Int = 1, rightButton: Bool = false) async throws {
        let source = try eventSource()
        let button: CGMouseButton = rightButton ? .right : .left
        post(try mouse(.mouseMoved, at: point, button: button, source: source))
        try await Task.sleep(for: pause)
        let downType: CGEventType = rightButton ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightButton ? .rightMouseUp : .leftMouseUp
        for state in 1...min(max(count, 1), 3) {
            let down = try mouse(downType, at: point, button: button, source: source)
            let up = try mouse(upType, at: point, button: button, source: source)
            down.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            post(down)
            post(up)
        }
    }

    static func drag(from start: CGPoint, to end: CGPoint) async throws {
        let source = try eventSource()
        let down = try mouse(.leftMouseDown, at: start, button: .left, source: source)
        let up = try mouse(.leftMouseUp, at: start, button: .left, source: source)
        post(try mouse(.mouseMoved, at: start, button: .left, source: source))
        try await Task.sleep(for: pause)

        post(down)
        defer { post(up) }
        let steps = min(max(Int(hypot(end.x - start.x, end.y - start.y) / 25), 8), 24)
        for step in 1...steps {
            try await Task.sleep(for: pause)
            let fraction = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            post(try mouse(.leftMouseDragged, at: point, button: .left, source: source))
            up.location = point
        }
        try await Task.sleep(for: pause)
    }

    static func scroll(at point: CGPoint, dx: Int, dy: Int) async throws {
        let source = try eventSource()
        post(try mouse(.mouseMoved, at: point, button: .left, source: source))
        var remaining = (x: min(max(dx, -100), 100), y: min(max(dy, -100), 100))
        while remaining.x != 0 || remaining.y != 0 {
            try await Task.sleep(for: pause)
            let step = (x: min(max(remaining.x, -10), 10), y: min(max(remaining.y, -10), 10))
            guard
                let event = CGEvent(
                    scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                    wheel1: Int32(-step.y), wheel2: Int32(-step.x), wheel3: 0)
            else { throw eventFailure }
            event.location = point
            event.flags = []
            post(event)
            remaining = (remaining.x - step.x, remaining.y - step.y)
        }
    }

    static func type(_ text: String) async throws {
        try validate(text)
        let source = try eventSource()
        for keystroke in keystrokes(for: text) {
            try Task.checkCancellation()
            switch keystroke {
            case .key(let name): try press(PilotKeyCombo(name))
            case .text(let chunk):
                let units = Array(chunk.utf16)
                let (down, up) = try keyEvents(0, source: source)
                for event in [down, up] {
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                post(down)
                post(up)
            }
            try await Task.sleep(for: .milliseconds(4))
        }
    }

    static func press(_ combo: PilotKeyCombo) throws {
        let source = try eventSource()
        let isCharacter = combo.key.count == 1
        let code =
            isCharacter
            ? layoutKeyCode(for: combo.key, command: combo.flags.contains(.maskCommand)) ?? combo.keyCode
            : combo.keyCode
        let (down, up) = try keyEvents(code, source: source)
        let flags = arrows.contains(combo.key) ? combo.flags.union([.maskNumericPad, .maskSecondaryFn]) : combo.flags
        down.flags = flags
        up.flags = flags
        post(down)
        post(up)
    }

    /// A tab moves focus, so whatever follows it needs its own safety check.
    nonisolated static func validate(_ text: String) throws {
        if let tab = text.firstIndex(of: "\t"), text.index(after: tab) != text.endIndex {
            throw PilotError.invalidAction("type cannot continue after a tab. Use a separate action for each field")
        }
        // AppKit reads control characters and U+F700 to U+F7FF as keys such as Delete and the arrows.
        let hasKeyCodes = text.unicodeScalars.contains { scalar in
            if (0xF700...0xF7FF).contains(scalar.value) { return true }
            return scalar.properties.generalCategory == .control && scalar != "\t" && !Character(scalar).isNewline
        }
        if hasKeyCodes { throw PilotError.invalidAction("type cannot contain control characters. Use key instead") }
    }

    nonisolated static func keystrokes(for text: String) -> [Keystroke] {
        var result: [Keystroke] = []
        var pending = ""
        func flush() {
            result += chunks(of: pending).map(Keystroke.text)
            pending = ""
        }
        for character in text {
            if character.isNewline {
                flush()
                result.append(.key("return"))
            } else if character == "\t" {
                flush()
                result.append(.key("tab"))
            } else {
                pending.append(character)
            }
        }
        flush()
        return result
    }

    nonisolated static func chunks(of text: String) -> [String] {
        var result: [String] = []
        var chunk = String.UnicodeScalarView()
        var units = 0
        for scalar in text.unicodeScalars {
            let width = UTF16.width(scalar)
            if units + width > maxChunkUnits {
                result.append(String(chunk))
                chunk = String.UnicodeScalarView()
                units = 0
            }
            chunk.append(scalar)
            units += width
        }
        if units > 0 { result.append(String(chunk)) }
        return result
    }

    private static let eventFailure = PilotError.invalidAction("macOS could not create the input event")

    private static func eventSource() throws -> CGEventSource {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw PilotError.missingPermission("Accessibility") }
        guard let source = CGEventSource(stateID: .privateState) else { throw eventFailure }
        // By default macOS ignores the physical mouse and keyboard briefly after a posted event.
        source.localEventsSuppressionInterval = 0
        source.userData = eventMarker
        return source
    }

    private static func mouse(
        _ type: CGEventType, at point: CGPoint, button: CGMouseButton, source: CGEventSource
    ) throws -> CGEvent {
        guard
            let event = CGEvent(
                mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        else { throw eventFailure }
        event.flags = []
        return event
    }

    private static func keyEvents(_ code: CGKeyCode, source: CGEventSource) throws -> (down: CGEvent, up: CGEvent) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { throw eventFailure }
        return (down, up)
    }

    private static func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: eventMarker)
        event.post(tap: .cghidEventTap)
    }

    // Key codes are physical positions, so on AZERTY the ANSI code for "a" would send cmd+q instead of cmd+a.
    private static func layoutKeyCode(for character: String, command: Bool) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let modifierState: UInt32 = command ? UInt32(cmdKey >> 8) : 0
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> CGKeyCode? in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in CGKeyCode(0)..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var units = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), modifierState, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, units.count, &length, &units)
                if status == noErr, length > 0, String(utf16CodeUnits: units, count: length) == character {
                    return code
                }
            }
            return nil
        }
    }
}
