#if DEBUG
    import AppKit

    @MainActor
    final class PilotSandbox {
        private let stateURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pilot-\(UUID().uuidString).json")
        private let executable = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pilot Sandbox \(UUID().uuidString.prefix(8))")
        private let fixture = Process()

        var processIdentifier: pid_t { fixture.processIdentifier }

        var state: PilotFixtureState {
            (try? JSONDecoder().decode(PilotFixtureState.self, from: Data(contentsOf: stateURL))) ?? PilotFixtureState()
        }

        func launch() async throws {
            guard AXIsProcessTrusted() else { throw PilotError.missingPermission("Accessibility") }
            guard let source = Bundle.main.executableURL else { throw PilotError.transport("no executable") }
            try FileManager.default.copyItem(at: source, to: executable)
            fixture.executableURL = executable
            fixture.arguments = ["--pilot-fixture", stateURL.path]
            try fixture.run()
            let isReady = await Self.eventually(15) {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == self.processIdentifier
                    && FileManager.default.fileExists(atPath: self.stateURL.path)
            }
            guard isReady else { throw PilotError.transport("The sandbox window did not come to the front.") }
        }

        func activate() {
            NSRunningApplication(processIdentifier: processIdentifier)?.activate(options: .activateAllWindows)
        }

        func tearDown() {
            if fixture.isRunning { fixture.terminate() }
            try? FileManager.default.removeItem(at: stateURL)
            try? FileManager.default.removeItem(at: executable)
        }

        static func eventually(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }
    }
#endif
