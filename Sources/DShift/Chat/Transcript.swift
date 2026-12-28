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

/// A segment as shown while a reply streams. `settled` chunks never change again, so only the short `live` rest is laid
/// out on each frame. One newline is dropped between chunks because each starts on its own line.
struct StreamedSegment: Equatable {
    let isCode: Bool
    var settled: [AttributedString] = []
    var live: AttributedString

    init(isCode: Bool, settled: [AttributedString], live: AttributedString) {
        self.isCode = isCode
        self.settled = settled
        self.live = live
    }

    init(_ segment: RenderedSegment) {
        switch segment {
        case .prose(_, let attributed): self.init(isCode: false, settled: [], live: attributed)
        case .code(let code): self.init(isCode: true, settled: [], live: AttributedString(code))
        }
    }
}

struct MarkdownCache {
    static let chunkLength = 800

    private var tail = ""
    private var nextPartIndex = 0
    private var committedSegments: [RenderedSegment] = []
    private var committedStreamed: [StreamedSegment] = []
    private var settledChunks: [AttributedString] = []
    /// How many UTF-8 bytes of `tail` are covered by `settledChunks`.
    private var settledLength = 0

    private var isProse: Bool { nextPartIndex.isMultiple(of: 2) }

    var segments: [RenderedSegment] {
        committedSegments + [renderPart(tail, isClosed: false)].compactMap { $0 }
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
    }

    /// Settles what has grown long enough, then returns every segment in its chunked form.
    mutating func streamedSegments() -> [StreamedSegment] {
        settleChunks()
        return committedStreamed + [streamedPart(tail, isClosed: false)].compactMap { $0 }
    }

    /// Drops the chunks once the reply is complete and shown from `segments`.
    mutating func finalize() {
        committedStreamed = committedSegments.map(StreamedSegment.init)
        settledChunks = []
        settledLength = 0
    }

    private mutating func commitPart(_ part: String) {
        if let segment = renderPart(part, isClosed: true) {
            committedSegments.append(segment)
            if settledChunks.isEmpty {
                committedStreamed.append(StreamedSegment(segment))
            } else if let streamed = streamedPart(part, isClosed: true) {
                committedStreamed.append(streamed)
            }
        }
        nextPartIndex += 1
        settledChunks = []
        settledLength = 0
    }

    private func renderPart(_ part: String, isClosed: Bool) -> RenderedSegment? {
        guard isProse else { return .code(MessageSegment.extractCode(part, isClosed: isClosed)) }
        let prose = part.trimmingCharacters(in: .newlines)
        return prose.isEmpty ? nil : .prose(prose, RenderedSegment.parseMarkdown(prose))
    }

    private func streamedPart(_ part: String, isClosed: Bool) -> StreamedSegment? {
        let live = render(unsettled(part), isClosed: isClosed)
        if isProse, settledChunks.isEmpty, live.characters.isEmpty { return nil }
        return StreamedSegment(isCode: !isProse, settled: settledChunks, live: live)
    }

    private func unsettled(_ part: String) -> Substring {
        part[part.utf8.index(part.startIndex, offsetBy: settledLength)...]
    }

    private func render(_ chunk: Substring, isClosed: Bool) -> AttributedString {
        var text: String
        if settledLength > 0 {
            text = String(chunk)
            while text.last?.isNewline == true { text.removeLast() }
        } else if isProse {
            text = chunk.trimmingCharacters(in: .newlines)
        } else {
            text = MessageSegment.extractCode(String(chunk), isClosed: isClosed)
        }
        return isProse ? RenderedSegment.parseMarkdown(text) : AttributedString(text)
    }

    private mutating func settleChunks() {
        while true {
            let open = unsettled(tail)
            guard open.utf8.count > Self.chunkLength * 2, let end = chunkEnd(in: open) else { return }
            settledChunks.append(render(open[..<end], isClosed: false))
            settledLength += open[...end].utf8.count
        }
    }

    /// The newline to break at: the last one within `chunkLength`, or else the first one after it.
    /// Blank lines go to the chunk below, because the ends of the first chunk and of the live text are trimmed.
    private func chunkEnd(in open: Substring) -> String.Index? {
        let body = open.drop { $0 == "\n" }
        let target = body.index(body.startIndex, offsetBy: Self.chunkLength, limitedBy: body.endIndex) ?? body.endIndex
        var search = body[..<target].lastIndex(of: "\n") ?? target
        while let newline = body[search...].firstIndex(of: "\n"),
            let last = body[..<newline].lastIndex(where: { $0 != "\n" })
        {
            let end = body.index(after: last)
            let rest = body[body.index(after: end)...]
            guard let next = rest.firstIndex(where: { $0 != "\n" }) else { return nil }
            if !isProse || Self.parsesSeparately(open[..<end], rest.prefix(Self.chunkLength)) { return end }
            search = next
        }
        return nil
    }

    /// False when a style such as **bold** spans the newline between the two, so splitting there would show its markers.
    private static func parsesSeparately(_ head: Substring, _ rest: Substring) -> Bool {
        let whole = RenderedSegment.parseMarkdown("\(head)\n\(rest)")
        let first = RenderedSegment.parseMarkdown(String(head))
        let characters = whole.characters
        guard
            let newline = characters.index(
                characters.startIndex, offsetBy: first.characters.count, limitedBy: characters.endIndex),
            newline < characters.endIndex, characters[newline] == "\n"
        else { return false }
        return AttributedString(whole[..<newline]) == first
            && AttributedString(whole[characters.index(after: newline)...])
                == RenderedSegment.parseMarkdown(String(rest))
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
    private var streamedSegments: [StreamedSegment] = []
    var displayedSegments: [StreamedSegment] {
        isStreaming ? streamedSegments : renderedSegments.map(StreamedSegment.init)
    }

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
        guard isStreaming else { return }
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
            streamedSegments = []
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
            streamedSegments = markdownCache.streamedSegments()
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
