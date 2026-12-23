import Foundation

enum Storage {
    static let memoryDir: URL = {
        let dir = Config.dataDir.appendingPathComponent("memory", isDirectory: true)
        Memory.seedIfNeeded(dir)
        return dir
    }()

    static let historyDir = Config.directory("history")
}

/// Memory is a plain folder of markdown files. The model searches and edits it with hidden tools;
/// only `me.md` and the file list are sent up front.
enum Memory {
    private static let maxListedFiles = 200

    private struct CacheEntry {
        /// Every folder, because adding a file to `people/` changes only that folder's stamp.
        let folderStamps: [String: FileStamp?]
        let profileStamp: FileStamp?
        let overview: String
    }

    private static let cacheLock = NSLock()
    private static var cache: [String: CacheEntry] = [:]

    static func overview(in dir: URL = Storage.memoryDir) -> String {
        let standardized = dir.standardizedFileURL
        let key = standardized.path
        let profileURL = standardized.appendingPathComponent("me.md")
        let profileStamp = FileStamp.forPath(profileURL.path)

        cacheLock.lock()
        let cached = cache[key]
        cacheLock.unlock()
        if let cached, cached.profileStamp == profileStamp,
            cached.folderStamps.allSatisfy({ FileStamp.forPath($0.key) == $0.value })
        {
            return cached.overview
        }

        let profile = (try? String(contentsOf: profileURL, encoding: .utf8)) ?? ""
        // Stamped before listing, so a file added in between makes the entry stale rather than hiding the file.
        let folderStamps = Dictionary(
            uniqueKeysWithValues: ([key] + subfolders(of: standardized)).map { ($0, FileStamp.forPath($0)) })
        let files = markdownFiles(in: standardized)
        let listing =
            files.prefix(maxListedFiles).joined(separator: "\n")
            + (files.count > maxListedFiles ? "\n(\(files.count - maxListedFiles) more)" : "")
        let overview = "## me.md\n\(profile)\n\n## Files\n\(listing)"

        cacheLock.lock()
        cache[key] = CacheEntry(folderStamps: folderStamps, profileStamp: profileStamp, overview: overview)
        cacheLock.unlock()
        return overview
    }

    static func invalidateCache() {
        cacheLock.lock()
        cache.removeAll()
        cacheLock.unlock()
    }

    fileprivate static func seedIfNeeded(_ dir: URL) {
        let fileManager = FileManager.default
        for folder in ["people", "projects"] {
            try? fileManager.createDirectory(at: dir.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let seeds = [
            "me.md": "# About me\n\n- Name:\n- Role:\n- Writing style:\n",
            "notes.md": "# Notes\n\n",
        ]
        for (name, contents) in seeds where !fileManager.fileExists(atPath: dir.appendingPathComponent(name).path) {
            try? contents.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    private static func subfolders(of dir: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey])
        else { return [] }
        return enumerator.compactMap { $0 as? URL }.filter(\.hasDirectoryPath).map(\.path)
    }

    private static func markdownFiles(in dir: URL) -> [String] {
        let root = dir.standardizedFileURL.path + "/"
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return enumerator.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "md" }
            .map { $0.standardizedFileURL.path.replacingOccurrences(of: root, with: "") }
            .sorted()
    }
}

/// Append-only JSONL chat log, one file per day.
enum ChatHistory {
    private struct Entry: Encodable {
        let timestamp: Date
        let role: String
        let text: String
        let app: String?
        let chat: UUID
    }

    static func append(role: String, text: String, app: String?, chat: UUID) {
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let file = Storage.historyDir.appendingPathComponent("\(day).jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(Entry(timestamp: Date(), role: role, text: text, app: app, chat: chat))
        else { return }
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(data)
        } else {
            try? data.write(to: file)
        }
    }
}

enum MemoryPath {
    /// Resolves a model-supplied relative path to a markdown file inside `rootPath`, or nil if it would escape it.
    /// Paths through a symlink are refused, including a linked file, so a link inside the folder can't point writes
    /// elsewhere.
    static func resolve(_ relativePath: String, inRoot rootPath: String) -> String? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~"), !trimmed.contains(":")
        else { return nil }
        let root = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
        let url = root.appendingPathComponent(trimmed).standardizedFileURL
        guard url.pathExtension == "md",
            url.path.hasPrefix(root.path + "/"),
            !hasSymlink(from: root, to: url)
        else { return nil }
        return url.path
    }

    private static func hasSymlink(from root: URL, to url: URL) -> Bool {
        var current = url
        while current.path.count > root.path.count {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: current.path)) != nil { return true }
            current.deleteLastPathComponent()
        }
        return false
    }
}

/// Claude's hosted web_fetch opens any link that already appeared in the conversation, tool results included. If a tool
/// echoed back a link the model wrote, injected instructions could put private text in that link and have it fetched. So
/// links in tool results and in the memory overview are disarmed, and re-armed when the model saves the text to memory.
enum FetchableLinks {
    static func disarmed(in text: String) -> String {
        text.replacingOccurrences(of: "://", with: "[:]//", options: .literal)
    }
    static func restored(in text: String) -> String {
        text.replacingOccurrences(of: "[:]//", with: "://", options: .literal)
    }
}
