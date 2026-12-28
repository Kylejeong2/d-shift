#if DEBUG
    import AppKit

    /// Drives the real transport, session, policy, and input code against `PilotFixture` with scripted model output.
    /// It moves the pointer and types, so run it on a disposable machine.
    @MainActor
    final class PilotEndToEnd {
        private struct Check {
            let name: String
            let passed: Bool
            let detail: String
        }

        private let sandbox = PilotSandbox()
        private var checks: [Check] = []
        private var delays: [Duration] = []
        private var firstActions: [Duration] = []

        static func run() async -> Int32 {
            let runner = PilotEndToEnd()
            defer { runner.sandbox.tearDown() }
            do {
                try await runner.sandbox.launch()
                try await runner.typesAndPresses()
                try await runner.clicksDragsAndScrolls()
                try await runner.asksBeforeSending()
                try await runner.neverTypesIntoPasswordFields()
                try await runner.yieldsToTheUser()
                try await runner.takesNewInstructions()
                try await runner.actsWhileTheUserIsTalking()
                await runner.measuresCapture()
            } catch {
                runner.record("scenario completed", false, error.localizedDescription)
            }
            return runner.report()
        }

        private var state: PilotFixtureState { sandbox.state }

        private func measuresCapture() async {
            let environment = PilotMac()
            await environment.start()
            var times: [Duration] = []
            for _ in 0..<20 {
                let start = ContinuousClock.now
                guard await environment.feed.latestJPEG() != nil else { break }
                times.append(ContinuousClock.now - start)
            }
            await environment.stop()
            guard let median = PilotMetrics.median(times) else {
                return print("TIMING frame to JPEG: no capture stream")
            }
            print("TIMING frame to JPEG, median: \(PilotMetrics.format(median)) over \(times.count) frames")
        }

        private func typesAndPresses() async throws {
            let server = try PilotScriptServer { step, seen in
                guard step == 1 else { return .init(text: "Saved.") }
                let name = Self.element("Name", in: seen)
                let save = Self.element("Save", in: seen)
                return .init(
                    arguments:
                        #"{"actions":[{"do":"set_value","element":\#(name),"text":"Ada {Lovelace}"},{"do":"press","element":\#(save)}]}"#,
                    trailingDelay: .milliseconds(1500))
            }
            let session = try await session(on: server)
            defer { end(session, server) }
            session.submit("Enter the name and save it")
            let saved = await eventually(6) { self.state.saved == 1 }
            record(
                "types a name and presses Save", saved && state.name == "Ada {Lovelace}",
                "\(state) \(server.haltReasons)")
            let finished = await eventually(6) { session.phase == .finished("Saved.") }
            record("finishes with the model's reply", finished, "\(session.phase)")
            if let started = session.metrics.startedAt, let first = session.metrics.timeToFirstAction,
                server.completions.count > 1
            {
                let lead = server.completions[1] - (started + first)
                record(
                    "acts before the model finishes its response", lead > .milliseconds(800), PilotMetrics.format(lead))
            } else {
                record("acts before the model finishes its response", false, "no timing")
            }
            collect(session)
        }

        private func clicksDragsAndScrolls() async throws {
            let frame = try fixtureFrame()
            let server = try PilotScriptServer { step, seen in
                guard step == 1 else { return .init(text: "Done.") }
                let notes = Self.frame("Notes", in: seen) ?? .zero
                let save = Self.frame("Save", in: seen) ?? .zero
                let canvas = CGPoint(x: save.minX + 440, y: save.midY - 200)
                return .init(
                    arguments: """
                        {"actions":[
                        {"do":"click","x":\(canvas.x),"y":\(canvas.y)},
                        {"do":"drag","x":\(canvas.x - 60),"y":\(canvas.y),"to_x":\(canvas.x + 60),"to_y":\(canvas.y + 30)},
                        {"do":"click","x":\(notes.midX),"y":\(notes.minY + 30)},
                        {"do":"type","text":"héllo 👋 wörld"},
                        {"do":"key","keys":"cmd+a"},
                        {"do":"type","text":"replaced"},
                        {"do":"scroll","x":\(notes.midX),"y":\(notes.minY + 60),"dy":10}]}
                        """)
            }
            let session = try await session(on: server)
            defer { end(session, server) }
            session.submit("Use the canvas and the notes")
            _ = await eventually(10) { if case .finished = session.phase { true } else { false } }
            _ = await eventually(2) { self.state.scrollOffset > 0 }
            record("clicks by coordinates", state.canvasClicks == 1, "\(state) window \(frame) \(server.haltReasons)")
            record("drags", state.canvasDrags == 1, "\(state)")
            record("types and uses shortcuts", state.notes == "replaced", state.notes)
            record("scrolls", state.scrollOffset > 0, "\(state.scrollOffset)")
            collect(session)
        }

        private func asksBeforeSending() async throws {
            let server = try PilotScriptServer { step, seen in
                guard step < 3 else { return .init(text: "Sent.") }
                return .init(
                    arguments: #"{"actions":[{"do":"press","element":\#(Self.element("Send", in: seen))}]}"#)
            }
            let session = try await session(on: server)
            defer { end(session, server) }
            session.submit("Send it")
            let asked = await eventually(6) { Self.isConfirming(session) }
            try await Task.sleep(for: .milliseconds(300))
            record(
                "waits for approval before Send", asked && state.sent == 0,
                "\(session.phase) sent \(state.sent) \(server.haltReasons)")
            session.resolveApproval(false)
            _ = await eventually(6) { !Self.isConfirming(session) }
            let askedAgain = await eventually(6) { Self.isConfirming(session) }
            record("a declined Send never happens", askedAgain && state.sent == 0, "sent \(state.sent)")
            session.resolveApproval(true)
            let sent = await eventually(6) { self.state.sent == 1 }
            record("an approved Send happens once", sent, "sent \(state.sent)")
            _ = await eventually(6) { if case .finished = session.phase { true } else { false } }
        }

        private func neverTypesIntoPasswordFields() async throws {
            let server = try PilotScriptServer { step, seen in
                guard step == 1 else {
                    return .init(text: seen.contains("password fields") ? "Blocked." : "Not blocked.")
                }
                let field = Self.element("Password", in: seen)
                return .init(
                    arguments: #"{"actions":[{"do":"press","element":\#(field)},{"do":"type","text":"hunter2"}]}"#)
            }
            let session = try await session(on: server)
            defer { end(session, server) }
            session.submit("Fill in the password")
            _ = await eventually(6) { if case .finished = session.phase { true } else { false } }
            record("never types into password fields", state.secret.isEmpty, "\(session.phase)")
            record(
                "blocks because it is a password field", session.phase == .finished("Blocked."),
                "\(session.phase) \(server.haltReasons)")
        }

        private func yieldsToTheUser() async throws {
            let server = try PilotScriptServer { step, seen in
                guard step == 1 else { return .init(text: "Resumed.") }
                let save = Self.element("Save", in: seen)
                return .init(
                    arguments: #"{"actions":[{"do":"wait","ms":1500},{"do":"press","element":\#(save)}]}"#)
            }
            let savedBefore = state.saved
            let session = try await session(on: server)
            let takeover = PilotTakeover(marker: PilotHands.eventMarker, onStop: { session.stop() })
            takeover.start(onTakeover: { session.pause() })
            defer {
                takeover.stop()
                end(session, server)
            }
            session.submit("Wait and then save")
            _ = await eventually(6) { session.phase != .working("Starting") }
            try await Task.sleep(for: .milliseconds(200))
            for step in 0..<12 {
                let event = CGEvent(
                    mouseEventSource: nil, mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: 100 + step * 10, y: 200), mouseButton: .left)
                event?.setIntegerValueField(.mouseEventDeltaX, value: 10)
                event?.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(10))
            }
            let paused = await eventually(3) { session.phase == .paused }
            try await Task.sleep(for: .milliseconds(1800))
            record(
                "mouse movement pauses the run", paused && state.saved == savedBefore,
                "\(session.phase) \(server.haltReasons)")
            session.resume()
            let resumed = await eventually(6) { session.phase == .finished("Resumed.") }
            record("continues only when asked", resumed && state.saved == savedBefore, "\(session.phase)")
        }

        private func takesNewInstructions() async throws {
            let server = try PilotScriptServer { step, seen in
                guard step == 1 else {
                    return .init(text: seen.contains("Also check the notes") ? "Heard." : "Missed.")
                }
                return .init(arguments: #"{"actions":[{"do":"wait","ms":600}]}"#, trailingDelay: .milliseconds(1200))
            }
            let session = try await session(on: server)
            defer { end(session, server) }
            session.submit("Wait")
            _ = await eventually(6) { session.metrics.actions == 1 }
            session.submit("Also check the notes")
            _ = await eventually(6) { if case .finished = session.phase { true } else { false } }
            let heard = server.steeringMessages == ["Also check the notes"] || session.phase == .finished("Heard.")
            record("new instructions reach a running task", heard, "\(server.steeringMessages) \(session.phase)")
        }

        private func actsWhileTheUserIsTalking() async throws {
            let server = try PilotScriptServer { _, seen in
                if seen.contains("Finished talking") { return .init(text: "Both done.") }
                if seen.contains("and please save it") {
                    return .init(
                        arguments: #"{"actions":[{"do":"press","element":\#(Self.element("Save", in: seen))}]}"#)
                }
                return .init(text: "-")
            }
            let savedBefore = state.saved
            let session = try await session(on: server)
            defer { end(session, server) }
            var listener = PilotListener()
            func hear(_ text: String, isFinal: Bool = false) {
                let segment = [PilotTranscription.Segment(id: "a", text: text)]
                let effects = listener.hear(
                    open: isFinal ? [] : segment, final: isFinal ? segment : [],
                    at: ProcessInfo.processInfo.systemUptime, in: .init(isRunning: session.isRunning))
                session.isTalking = true
                for case .speech(let piece, _) in effects {
                    session.hear(PilotPrompt.speech(piece.text, isTalking: listener.isTalking))
                }
                session.isTalking = listener.isTalking
            }
            hear("This is the form and")
            try await Task.sleep(for: .milliseconds(700))
            let waited = session.isRunning && session.metrics.actions == 0
            hear("This is the form and please save it and then")
            let saved = await eventually(4) { self.state.saved == savedBefore + 1 }
            record(
                "acts while the user is still talking", waited && saved && listener.isTalking,
                "\(session.phase) saved \(state.saved) \(server.haltReasons)")
            hear("This is the form and please save it and then tell me.", isFinal: true)
            let finished = await eventually(6) { session.phase == .finished("Both done.") }
            record(
                "finishes once the sentence ends, without repeating", finished && state.saved == savedBefore + 1,
                "\(session.phase) saved \(state.saved)")
        }

        private func session(on server: PilotScriptServer) async throws -> PilotSession {
            let url = try await server.start()
            sandbox.activate()
            let environment = PilotMac()
            await environment.start()
            let session = PilotSession(
                environment: environment, model: PilotModels.all[0],
                makeTransport: {
                    PilotSocketTransport(
                        model: $0, instructions: PilotPrompt.instructions, tools: PilotPrompt.tools, apiKey: "sandbox",
                        url: url)
                })
            session.warmUp()
            try await Task.sleep(for: .milliseconds(400))
            return session
        }

        private func end(_ session: PilotSession, _ server: PilotScriptServer) {
            session.stop()
            server.stop()
        }

        private func collect(_ session: PilotSession) {
            delays += session.metrics.dispatchDelays
            if let first = session.metrics.timeToFirstAction { firstActions.append(first) }
        }

        private func fixtureFrame() throws -> CGRect {
            let app = AXUIElementCreateApplication(sandbox.processIdentifier)
            guard let window = AXSnapshot.element(app, kAXFocusedWindowAttribute), let frame = AXSnapshot.frame(window)
            else { throw PilotError.transport("the sandbox window is not readable") }
            return frame
        }

        private func eventually(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            await PilotSandbox.eventually(seconds, condition)
        }

        private func record(_ name: String, _ passed: Bool, _ detail: String) {
            checks.append(Check(name: name, passed: passed, detail: detail))
            print(passed ? "PASS" : "FAIL", name, passed ? "" : "(\(detail))")
        }

        private func report() -> Int32 {
            if let first = PilotMetrics.median(firstActions) {
                print("TIMING first action, scripted model, median: \(PilotMetrics.format(first))")
            }
            if let delay = PilotMetrics.median(delays) {
                let text = String(format: "%.2f ms", PilotMetrics.milliseconds(delay))
                print("TIMING action closed to execution, median: \(text) over \(delays.count) actions")
            }
            let failures = checks.filter { !$0.passed }.count
            print("RESULT \(checks.count - failures) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }

        private static func isConfirming(_ session: PilotSession) -> Bool {
            if case .confirming = session.phase { true } else { false }
        }

        private nonisolated static func line(_ label: String, in text: String) -> Substring? {
            text.split(separator: "\n").last { $0.contains("\"\(label)\"") }
        }

        private nonisolated static func element(_ label: String, in text: String) -> Int {
            line(label, in: text).flatMap { $0.split(separator: " ").first }.flatMap { Int($0) } ?? -1
        }

        private nonisolated static func frame(_ label: String, in text: String) -> CGRect? {
            guard let line = line(label, in: text), let open = line.lastIndex(of: "["),
                let close = line.lastIndex(of: "]")
            else { return nil }
            let numbers = line[open..<close].split { !$0.isNumber && $0 != "-" }.compactMap { Double($0) }
            guard numbers.count == 4 else { return nil }
            return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
    }
#endif
