import Foundation

struct PilotMetrics {
    private(set) var startedAt: ContinuousClock.Instant?
    private(set) var firstActionAt: ContinuousClock.Instant?
    private(set) var finishedAt: ContinuousClock.Instant?
    private(set) var stepDurations: [Duration] = []
    private(set) var dispatchDelays: [Duration] = []
    private(set) var actions = 0
    private(set) var inputTokens = 0
    private(set) var cachedTokens = 0
    private(set) var outputTokens = 0
    private var stepStartedAt: ContinuousClock.Instant?

    mutating func begin() {
        self = PilotMetrics()
        startedAt = .now
        stepStartedAt = .now
    }

    mutating func recordAction(closedAt: ContinuousClock.Instant) {
        let now = ContinuousClock.now
        if firstActionAt == nil { firstActionAt = now }
        dispatchDelays.append(now - closedAt)
        actions += 1
    }

    mutating func recordStep(input: Int, cached: Int, output: Int) {
        inputTokens += input
        cachedTokens += cached
        outputTokens += output
        let now = ContinuousClock.now
        if let stepStartedAt { stepDurations.append(now - stepStartedAt) }
        stepStartedAt = now
    }

    mutating func finish() { finishedAt = .now }

    var timeToFirstAction: Duration? {
        guard let startedAt, let firstActionAt else { return nil }
        return firstActionAt - startedAt
    }

    var total: Duration? {
        guard let startedAt, let finishedAt else { return nil }
        return finishedAt - startedAt
    }

    func cost(for model: PilotModel) -> Double? {
        guard model.outputPrice > 0 else { return nil }
        let uncached = Double(max(inputTokens - cachedTokens, 0))
        return
            (uncached * model.inputPrice + Double(cachedTokens) * model.cachedPrice
            + Double(outputTokens) * model.outputPrice) / 1_000_000
    }

    func summary(for model: PilotModel) -> String {
        var parts: [String] = []
        if let timeToFirstAction { parts.append("first action \(Self.format(timeToFirstAction))") }
        if let step = Self.median(stepDurations) { parts.append("step \(Self.format(step))") }
        if let total { parts.append("total \(Self.format(total))") }
        parts.append("\(actions) action\(actions == 1 ? "" : "s")")
        if let cost = cost(for: model) { parts.append(String(format: "$%.3f", cost)) }
        return parts.joined(separator: " · ")
    }

    static func median(_ values: [Duration]) -> Duration? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[values.count / 2]
    }

    static func format(_ duration: Duration) -> String {
        let milliseconds = Self.milliseconds(duration)
        return milliseconds < 1000
            ? "\(Int(milliseconds.rounded())) ms" : String(format: "%.1f s", milliseconds / 1000)
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }
}
