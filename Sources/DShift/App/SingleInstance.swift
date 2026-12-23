import AppKit

/// Keeps one D-Shift running per user, whichever binary or worktree it was built from, so only one sidebar answers
/// Shift Shift. Launching the same app again asks the running copy to show its sidebar and quits. Launching a different
/// variant (D-Shift while D-Shift Dev runs, or the reverse) replaces the running copy. `scripts/dev.sh` stops the
/// running copy first when it wants to replace it.
enum SingleInstance {
    /// `scripts/dev.sh` reads the running copy's pid from here, so keep the two in sync.
    private static let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent("dshift.lock")
    private static var signalSources: [DispatchSourceSignal] = []

    private static let takeoverTimeout: TimeInterval = 5

    /// Exits if another copy of this variant is running, and quits a copy of a different variant. After that, holds the
    /// lock for the life of the process and calls `onRelaunch` whenever someone launches D-Shift again.
    static func claim(onRelaunch: @escaping @MainActor () -> Void) {
        let fd = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else {
            Log.info("instance", "couldn't open \(lockURL.path); running without the single-instance check")
            return
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let holder = holderPID(fd)
            guard let holder, isOtherVariant(holder), takeOver(fd, from: holder) else {
                if let holder { kill(holder, SIGUSR1) }
                print("D-Shift is already running; showing its sidebar.")
                exit(0)
            }
        }
        // Before the pid is published, because an unhandled SIGUSR1 kills the process.
        handle(SIGUSR1) { onRelaunch() }
        // SIGTERM's default action skips `applicationWillTerminate`, which would leave Codex runs behind.
        handle(SIGTERM) { NSApp.terminate(nil) }
        // The descriptor stays open on purpose; the kernel releases the lock when the process exits.
        ftruncate(fd, 0)
        _ = "\(getpid())".withCString { write(fd, $0, strlen($0)) }
    }

    /// Nil unless the pid belongs to a D-Shift. A copy that just took the lock may not have replaced the last holder's
    /// pid yet, and the system reuses pids.
    private static func holderPID(_ fd: Int32) -> pid_t? {
        var buffer = [CChar](repeating: 0, count: 32)
        guard pread(fd, &buffer, buffer.count - 1, 0) > 0,
            let pid = pid_t(String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1
        else { return nil }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0, String(cString: path).hasSuffix("/DShift")
        else { return nil }
        return pid
    }

    private static func isOtherVariant(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier != Bundle.main.bundleIdentifier
    }

    private static func takeOver(_ fd: Int32, from pid: pid_t) -> Bool {
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(takeoverTimeout)
        while Date() < deadline {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
            usleep(50_000)
        }
        return false
    }

    private static func handle(_ signalNumber: Int32, _ action: @escaping @MainActor () -> Void) {
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { action() } }
        source.resume()
        signalSources.append(source)
    }
}
