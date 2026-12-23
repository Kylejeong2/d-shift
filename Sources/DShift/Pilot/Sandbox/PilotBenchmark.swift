#if DEBUG
    import AppKit

    @MainActor
    enum PilotBenchmark {
        private struct Job {
            let name: String
            let instruction: String
            let isDone: (PilotFixtureState) -> Bool
        }

        private static let jobs = [
            Job(name: "form", instruction: "Set Name to Ada and press Save.") { $0.name == "Ada" && $0.saved > 0 },
            Job(name: "canvas", instruction: "Click once in the middle of the large teal square.") {
                $0.canvasClicks > 0
            },
            Job(name: "notes", instruction: "Write the first five prime numbers in Notes, separated by commas.") {
                $0.notes.filter { !$0.isWhitespace }.contains("2,3,5,7,11")
            },
        ]

        static func run(modelIDs: [String], rounds: Int = 3) async -> Int32 {
            let models = PilotModels.all.filter { modelIDs.isEmpty || modelIDs.contains($0.id) }
            var isClean = true
            print("model\ttask\tpassed\tfirst action\tstep\ttotal\tcost")
            for model in models {
                guard (try? PilotModels.apiKey(for: model)) != nil else {
                    print("\(model.id)\tskipped, no API key")
                    continue
                }
                for job in jobs {
                    var metrics: [PilotMetrics] = []
                    var passed = 0
                    for _ in 0..<rounds {
                        do {
                            let (result, isDone) = try await run(job, on: model)
                            metrics.append(result)
                            if isDone { passed += 1 }
                        } catch {
                            print("\(model.id)\t\(job.name)\t\(error.localizedDescription)")
                        }
                    }
                    isClean = isClean && passed == rounds
                    let costs = metrics.compactMap { $0.cost(for: model) }
                    print(
                        [
                            model.id, job.name, "\(passed)/\(rounds)",
                            describe(metrics.compactMap(\.timeToFirstAction)),
                            describe(metrics.flatMap(\.stepDurations)), describe(metrics.compactMap(\.total)),
                            costs.isEmpty
                                ? "unknown" : String(format: "$%.4f", costs.reduce(0, +) / Double(costs.count)),
                        ].joined(separator: "\t"))
                }
            }
            return isClean ? 0 : 1
        }

        private static func run(_ job: Job, on model: PilotModel) async throws -> (PilotMetrics, Bool) {
            let sandbox = PilotSandbox()
            defer { sandbox.tearDown() }
            try await sandbox.launch()
            let environment = PilotMac()
            await environment.start()
            defer { Task { await environment.stop() } }
            let session = PilotSession(environment: environment, model: model) {
                try PilotModels.makeTransport(
                    for: $0, instructions: PilotPrompt.instructions, tools: PilotPrompt.tools)
            }
            defer { session.stop() }
            session.warmUp()
            try await Task.sleep(for: .seconds(1))
            session.submit(job.instruction)
            _ = await PilotSandbox.eventually(60) { !session.isRunning }
            if case .failed(let reason) = session.phase { throw PilotError.transport(reason) }
            return (session.metrics, job.isDone(sandbox.state))
        }

        private static func describe(_ durations: [Duration]) -> String {
            PilotMetrics.median(durations).map(PilotMetrics.format) ?? "none"
        }
    }
#endif
