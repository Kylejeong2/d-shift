import AppKit
import ScreenCaptureKit
import VideoToolbox

@MainActor
final class PilotScreenFeed {
    nonisolated static let maxLongEdge: CGFloat = 1568

    private(set) var isAvailable = false
    private(set) var space = PilotSpace()
    private var stream: SCStream?
    private var frames: FrameStore?
    private var displayID: CGDirectDisplayID?
    private var excludesOwnWindows = false
    private var privateApps: Set<pid_t> = []
    private var hiddenApps: Set<pid_t> = []
    private var pending: Task<Void, Never>?

    var lastChangeAt: ContinuousClock.Instant? { isAvailable ? frames?.lastChangeAt : nil }

    deinit {
        stream?.stopCapture(completionHandler: nil)
    }

    /// Starts capturing the display, or restarts when the display, its size, the stream's health or the set of running
    /// password managers changed.
    func start(display: CGDirectDisplayID) async {
        await enqueue { await $0.restartIfNeeded(display) }
    }

    func stop() async {
        await enqueue { await $0.halt() }
    }

    func latestJPEG(quality: CGFloat = 0.7) async -> Data? {
        guard isAvailable, let frames else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(300)
        while frames.latest == nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(8))
        }
        guard let buffer = frames.latest else { return nil }
        return await Task.detached(priority: .userInitiated) {
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
            return image.flatMap { ImageEncoding.jpeg(from: $0, quality: quality) }
        }.value
    }

    nonisolated static func space(for bounds: CGRect) -> PilotSpace {
        let longEdge = max(bounds.width, bounds.height)
        return PilotSpace(origin: bounds.origin, scale: longEdge > maxLongEdge ? maxLongEdge / longEdge : 1)
    }

    nonisolated static func display(containing frame: CGRect) -> CGDirectDisplayID {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetDisplaysWithRect(frame, 16, &displays, &count) == .success else { return CGMainDisplayID() }
        func overlap(_ display: CGDirectDisplayID) -> CGFloat {
            let shared = CGDisplayBounds(display).intersection(frame)
            return shared.width * shared.height
        }
        return displays.prefix(Int(count)).max { overlap($0) < overlap($1) } ?? CGMainDisplayID()
    }

    /// An app without windows can be missing from the shareable content, so one that shows a window later without being
    /// hidden also counts as a change.
    nonisolated static func exposesPrivateApps(
        running: Set<pid_t>, known: Set<pid_t>, hidden: Set<pid_t>, onScreen: () -> Set<pid_t>
    ) -> Bool {
        if running != known { return true }
        let unhidden = running.subtracting(hidden)
        return !unhidden.isEmpty && !unhidden.isDisjoint(with: onScreen())
    }

    private static func runningPrivateApps() -> Set<pid_t> {
        let apps = NSWorkspace.shared.runningApplications.filter {
            PilotPolicy.isPrivate(bundleID: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "")
        }
        return Set(apps.map(\.processIdentifier))
    }

    private nonisolated static func appsOnScreen() -> Set<pid_t> {
        let windows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return Set(windows.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
    }

    private func enqueue(_ work: @escaping @MainActor (PilotScreenFeed) async -> Void) async {
        let previous = pending
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
        }
        pending = task
        await task.value
    }

    private func restartIfNeeded(_ display: CGDirectDisplayID) async {
        guard CGPreflightScreenCaptureAccess() else { return await halt() }
        let bounds = CGDisplayBounds(display)
        let newSpace = Self.space(for: bounds)
        let running = Self.runningPrivateApps()
        let isCurrent =
            isAvailable && displayID == display && space == newSpace && excludesOwnWindows
            && !Self.exposesPrivateApps(
                running: running, known: privateApps, hidden: hiddenApps, onScreen: Self.appsOnScreen)
        if isCurrent, frames?.hasStopped == false { return }
        await halt()

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let target = content.displays.first(where: { $0.displayID == display }) else { return }
            let hidden = content.applications.filter {
                $0.processID == getpid() || running.contains($0.processID)
                    || PilotPolicy.isPrivate(bundleID: $0.bundleIdentifier, name: $0.applicationName)
            }
            let configuration = SCStreamConfiguration()
            configuration.width = Int((bounds.width * newSpace.scale).rounded())
            configuration.height = Int((bounds.height * newSpace.scale).rounded())
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            configuration.queueDepth = 3
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.showsCursor = false

            let store = FrameStore()
            let filter = SCContentFilter(display: target, excludingApplications: hidden, exceptingWindows: [])
            let newStream = SCStream(filter: filter, configuration: configuration, delegate: store)
            try newStream.addStreamOutput(store, type: .screen, sampleHandlerQueue: store.queue)
            try await newStream.startCapture()
            stream = newStream
            frames = store
            space = newSpace
            displayID = display
            privateApps = running
            hiddenApps = Set(hidden.map(\.processID))
            excludesOwnWindows = hiddenApps.contains(getpid())
            isAvailable = true
        } catch {
            Log.info("pilot", "screen feed unavailable: \(error.localizedDescription)")
        }
    }

    private func halt() async {
        let old = stream
        stream = nil
        frames = nil
        displayID = nil
        isAvailable = false
        try? await old?.stopCapture()
    }
}

private final class FrameStore: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "dshift.pilot.frames", qos: .userInteractive)
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var changedAt = ContinuousClock.now
    private var stopped = false

    var latest: CVPixelBuffer? { lock.withLock { buffer } }
    var lastChangeAt: ContinuousClock.Instant { lock.withLock { changedAt } }
    var hasStopped: Bool { lock.withLock { stopped } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = CMSampleBufferGetImageBuffer(sample),
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let info = attachments.first,
            let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue
        else { return }
        let hasChanges = (info[.dirtyRects] as? [Any])?.isEmpty == false
        lock.withLock {
            buffer = pixels
            if hasChanges { changedAt = .now }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock {
            stopped = true
            buffer = nil
        }
    }
}
