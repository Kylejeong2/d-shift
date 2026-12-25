import AppKit

/// Bumped on every revealed frame so the transcript can stay pinned to the bottom.
@MainActor
final class ScrollSignal: ObservableObject {
    @Published var tick = 0
}

/// A screenshot or image the user attached to a message, already downscaled and JPEG-encoded for upload.
struct Attachment: Identifiable {
    private static let maxLongEdgePixels: CGFloat = 1568

    /// Where an appshot came from, shown on its chip and told to the model.
    struct Source {
        let appName: String
        let windowTitle: String
        let icon: NSImage?
    }

    let id: UUID
    let image: NSImage
    let jpeg: Data
    var source: Source?

    init?(image source: NSImage) {
        guard let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, Self.maxLongEdgePixels / CGFloat(max(cgImage.width, cgImage.height)))
        let size = NSSize(width: CGFloat(cgImage.width) * scale, height: CGFloat(cgImage.height) * scale)
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        NSImage(cgImage: cgImage, size: size).draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]),
            let image = NSImage(data: jpeg)
        else { return nil }
        self.id = UUID()
        self.image = image
        self.jpeg = jpeg
    }

    init?(jpeg: Data, id: UUID = UUID()) {
        guard let image = NSImage(data: jpeg) else { return nil }
        self.id = id
        self.image = image
        self.jpeg = jpeg
    }
}

struct QueuedMessage: Identifiable {
    let id = UUID()
    let text: String
    var attachments: [Attachment] = []
}

enum TranscriptEntry: Identifiable {
    case text(TextEntry)
    case tool(ToolCallEntry)

    var id: UUID {
        switch self {
        case .text(let entry): entry.id
        case .tool(let entry): entry.id
        }
    }
}

enum RenderedSegment: Equatable {
    case prose(String, AttributedString)
    case code(String)

    static func parseMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    static func render(_ text: String) -> [RenderedSegment] {
        MessageSegment.split(text).map { segment in
            switch segment {
            case .prose(let prose):
                .prose(prose, parseMarkdown(prose))
            case .code(let code):
                .code(code)
            }
        }
    }
}

struct MarkdownCache {
    private var tail = ""
    private var nextPartIndex = 0
    private var committedSegments: [RenderedSegment] = []
    private var trailingSegment: RenderedSegment?
    private var committedProsePrefix = ""
    private var committedProseAttributed = AttributedString()
    private var usedParagraphCache = false

    var segments: [RenderedSegment] {
        if let trailingSegment {
            committedSegments + [trailingSegment]
        } else {
            committedSegments
        }
    }

    mutating func append(_ chunk: some StringProtocol) {
        guard !chunk.isEmpty else { return }
        let oldEndOffset = tail.utf8.count
        tail.append(contentsOf: chunk)

        var searchStart = tail.utf8.index(tail.utf8.startIndex, offsetBy: oldEndOffset)
        for _ in 0..<2 where searchStart > tail.startIndex {
            searchStart = tail.index(before: searchStart)
        }

        while let range = tail.range(of: "```", range: searchStart..<tail.endIndex) {
            let completedPart = String(tail[..<range.lowerBound])
            commitPart(completedPart)
            tail.removeSubrange(..<range.upperBound)
            searchStart = tail.startIndex
        }

        updateTrailingSegment()
    }

    mutating func finalize() {
        guard usedParagraphCache, nextPartIndex.isMultiple(of: 2) else { return }
        let prose = tail.trimmingCharacters(in: .newlines)
        if !prose.isEmpty {
            trailingSegment = .prose(prose, RenderedSegment.parseMarkdown(prose))
        }
        resetProseParagraphCache()
    }

    private mutating func commitPart(_ part: String) {
        if nextPartIndex.isMultiple(of: 2) {
            let prose = part.trimmingCharacters(in: .newlines)
            if !prose.isEmpty {
                if case .prose(let cachedProse, let cachedAttributed) = trailingSegment,
                    cachedProse == prose, !usedParagraphCache
                {
                    committedSegments.append(.prose(prose, cachedAttributed))
                } else {
                    committedSegments.append(.prose(prose, RenderedSegment.parseMarkdown(prose)))
                }
            }
        } else {
            committedSegments.append(.code(MessageSegment.extractCode(part, isClosed: true)))
        }
        nextPartIndex += 1
        trailingSegment = nil
        resetProseParagraphCache()
    }

    private mutating func updateTrailingSegment() {
        if nextPartIndex.isMultiple(of: 2) {
            let prose = tail.trimmingCharacters(in: .newlines)
            if prose.isEmpty {
                trailingSegment = nil
            } else {
                trailingSegment = .prose(prose, parseTrailingProse(prose))
            }
        } else {
            trailingSegment = .code(MessageSegment.extractCode(tail, isClosed: false))
        }
    }

    private mutating func parseTrailingProse(_ prose: String) -> AttributedString {
        if !committedProsePrefix.isEmpty, !prose.hasPrefix(committedProsePrefix) {
            resetProseParagraphCache()
        }

        let startIndex = prose.utf8.index(prose.utf8.startIndex, offsetBy: committedProsePrefix.utf8.count)
        var remaining = prose[startIndex...]

        while let range = remaining.range(of: "\n\n"), range.upperBound < remaining.endIndex {
            let paragraph = String(remaining[..<range.lowerBound])
            committedProseAttributed.append(RenderedSegment.parseMarkdown(paragraph))
            committedProseAttributed.append(AttributedString("\n\n"))
            committedProsePrefix.append(contentsOf: remaining[..<range.upperBound])
            usedParagraphCache = true
            remaining = remaining[range.upperBound...]
        }

        if committedProsePrefix.isEmpty {
            return RenderedSegment.parseMarkdown(prose)
        }

        var combined = committedProseAttributed
        combined.append(RenderedSegment.parseMarkdown(String(remaining)))
        return combined
    }

    private mutating func resetProseParagraphCache() {
        committedProsePrefix = ""
        committedProseAttributed = AttributedString()
        usedParagraphCache = false
    }
}

/// A message whose streamed text is revealed on a per-frame clock instead of in network-sized bursts.
/// Each frame drains a fraction of the backlog, so output stays smooth and never lags far behind the network.
@MainActor
final class TextEntry: ObservableObject, Identifiable {
    enum Role { case user, assistant }

    private static let frameInterval: TimeInterval = 1.0 / 60
    private static let framesToDrainBacklog = 8

    let id = UUID()
    let role: Role
    let attachments: [Attachment]
    @Published private(set) var text: String
    /// Lazy so that reopening a long chat only parses the messages whose rows are shown.
    private(set) lazy var renderedSegments: [RenderedSegment] = markdownCache.segments
    /// True while streamed text is still being revealed, so the view can show a caret.
    @Published private(set) var isStreaming = false

    private lazy var markdownCache: MarkdownCache = {
        var cache = MarkdownCache()
        if role == .assistant {
            cache.append(text)
            cache.finalize()
        }
        return cache
    }()
    private var pending = ""
    private var timer: Timer?
    private weak var scroll: ScrollSignal?

    init(role: Role, text: String = "", attachments: [Attachment] = [], scroll: ScrollSignal? = nil) {
        self.role = role
        self.attachments = attachments
        self.text = text
        self.scroll = scroll
    }

    func enqueue(_ chunk: String) {
        pending += chunk
        isStreaming = true
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.revealFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func flush() {
        if !pending.isEmpty {
            if role == .assistant {
                markdownCache.append(pending)
            }
            text += pending
            pending = ""
        }
        if role == .assistant {
            markdownCache.finalize()
            renderedSegments = markdownCache.segments
        }
        isStreaming = false
        stopTimer()
    }

    private func revealFrame() {
        guard !pending.isEmpty else { return stopTimer() }
        let step = max(1, pending.count / Self.framesToDrainBacklog)
        let cut = pending.index(pending.startIndex, offsetBy: step, limitedBy: pending.endIndex) ?? pending.endIndex
        let chunk = pending[..<cut]
        if role == .assistant {
            markdownCache.append(chunk)
            renderedSegments = markdownCache.segments
        }
        text += chunk
        pending.removeSubrange(..<cut)
        scroll?.tick += 1
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

@MainActor
final class ToolCallEntry: ObservableObject, Identifiable {
    enum Status { case preparing, awaitingApproval, running, succeeded, failed, denied, cancelled }

    let id = UUID()
    let toolUseID: String
    let name: String
    @Published var input: JSON = [:]
    @Published var status: Status = .preparing {
        didSet {
            if status == .running { startedAt = Date() }
            if [.succeeded, .failed, .denied, .cancelled].contains(status) { finishedAt = Date() }
        }
    }
    @Published private(set) var startedAt: Date?
    @Published private(set) var finishedAt: Date?
    @Published var output = ""
    @Published var image: NSImage?

    private var approval: CheckedContinuation<Bool, Never>?

    init(toolUseID: String, name: String) {
        self.toolUseID = toolUseID
        self.name = name
    }

    var inputSummary: String {
        guard !input.isEmpty,
            let data = try? JSONSerialization.data(
                withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func requestApproval() async -> Bool {
        status = .awaitingApproval
        return await withCheckedContinuation { approval = $0 }
    }

    var isFinished: Bool { finishedAt != nil }

    /// Set while the tool runs; stops just this call.
    var onCancel: (() -> Void)?
    private(set) var isCancelRequested = false

    func cancel() {
        isCancelRequested = true
        onCancel?()
    }

    func resolveApproval(_ approved: Bool) {
        approval?.resume(returning: approved)
        approval = nil
    }

    /// App the running tool is asking permission to control, e.g. Codex Computer Use asking for "Slack".
    @Published private(set) var accessRequest: String?
    private var access: CheckedContinuation<AppAccess, Never>?

    func requestAccess(app: String) async -> AppAccess {
        accessRequest = app
        return await withCheckedContinuation { access = $0 }
    }

    func resolveAccess(_ decision: AppAccess) {
        accessRequest = nil
        access?.resume(returning: decision)
        access = nil
    }
}

enum AppAccess { case once, always, deny }
