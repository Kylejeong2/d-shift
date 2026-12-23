import Foundation

struct FileStamp: Equatable {
    let sec: Int
    let nsec: Int
    let size: Int64

    static func forPath(_ path: String) -> FileStamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileStamp(sec: info.st_mtimespec.tv_sec, nsec: info.st_mtimespec.tv_nsec, size: info.st_size)
    }
}

/// Settings come from the process environment first, then dotenv files, then the keychain (where the app's
/// setup screen saves the API key).
/// Nothing user-specific is hardcoded so the app works the same for anyone who clones the repo.
enum Config {
    private struct DotenvCacheEntry {
        let stamp: FileStamp?
        let values: [String: String]
    }

    private static let cacheLock = NSLock()
    private static var dotenvCache: [String: DotenvCacheEntry] = [:]
    private static var keychainCache: [String: String?] = [:]

    static func value(_ name: String) -> String? {
        if let value = ProcessInfo.processInfo.environment[name], !value.isEmpty { return value }
        return dotenvFiles.lazy.compactMap { dotenvValue(name, in: $0) }.first ?? cachedKeychainValue(name)
    }

    static func invalidateKeychainCache(for account: String? = nil) {
        cacheLock.lock()
        if let account {
            keychainCache.removeValue(forKey: account)
        } else {
            keychainCache.removeAll()
        }
        cacheLock.unlock()
    }

    static func clearCache() {
        cacheLock.lock()
        dotenvCache.removeAll()
        keychainCache.removeAll()
        cacheLock.unlock()
    }

    /// Where memory and chat history live. Defaults to Application Support so personal data sits outside the repo.
    static let dataDir: URL = {
        let dir: URL
        if let custom = value("DSHIFT_DATA_DIR") {
            let base = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
            // Both installed apps read the same ~/.config/dshift/.env, and must not end up sharing data through it.
            dir =
                AppVariant.current.isDev
                ? base.appendingPathComponent(AppVariant.current.dataFolderName, isDirectory: true) : base
        } else {
            dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(AppVariant.current.dataFolderName, isDirectory: true)
        }
        // Private when created, since a custom folder may sit somewhere other users can read.
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }()

    /// A subdirectory of `base` (the data dir by default), created on first use.
    static func directory(_ name: String, in base: URL = dataDir) -> URL {
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let dotenvFiles = dotenvFiles(
        variant: .current, workingDirectory: FileManager.default.currentDirectoryPath)

    /// Only `swift run` reads `./.env`. An installed app started from a terminal would otherwise trust the `.env` of
    /// whatever folder it was started in, and `DSHIFT_CODEX_PATH` names a program to run.
    static func dotenvFiles(variant: AppVariant, workingDirectory: String) -> [URL] {
        let shared = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/dshift/.env")
        if variant.isBundled { return [shared] }
        return [URL(fileURLWithPath: workingDirectory).appendingPathComponent(".env"), shared]
    }

    private static func cachedKeychainValue(_ name: String) -> String? {
        cacheLock.lock()
        if let cached = keychainCache[name] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let value = Keychain.read(name)

        cacheLock.lock()
        keychainCache[name] = value
        cacheLock.unlock()
        return value
    }

    /// Reads `NAME=value` (optionally prefixed with `export`, optionally quoted) from a dotenv file.
    static func dotenvValue(_ name: String, in file: URL) -> String? {
        let path = file.standardizedFileURL.path
        let stamp = FileStamp.forPath(path)

        cacheLock.lock()
        if let entry = dotenvCache[path], entry.stamp == stamp {
            let value = entry.values[name]
            cacheLock.unlock()
            return value
        }
        cacheLock.unlock()

        let values: [String: String]
        if stamp != nil, let contents = try? String(contentsOf: file, encoding: .utf8) {
            values = parseDotenv(contents)
        } else {
            values = [:]
        }

        cacheLock.lock()
        dotenvCache[path] = DotenvCacheEntry(stamp: stamp, values: values)
        cacheLock.unlock()
        return values[name]
    }

    private static func parseDotenv(_ contents: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst("export ".count)) }
            guard let eqIndex = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIndex])
            guard !key.isEmpty, values[key] == nil else { continue }
            let value = line[line.index(after: eqIndex)...]
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !value.isEmpty { values[key] = value }
        }
        return values
    }
}
