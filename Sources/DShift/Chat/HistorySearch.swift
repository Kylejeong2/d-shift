import Foundation

/// The saved chats behind the history popover and the ones that match its search field.
struct HistorySearch {
    var query = ""
    private(set) var chats: [SavedChat]?
    private var matches: Set<UUID>?

    var needle: String { query.trimmingCharacters(in: .whitespaces) }

    /// Nil until the chats have loaded and been searched once. After that it keeps the previous matches until `show`
    /// replaces them.
    var visible: [SavedChat]? {
        guard let chats else { return nil }
        guard !needle.isEmpty else { return chats }
        return matches.map { matches in chats.filter { matches.contains($0.id) } }
    }

    mutating func load(_ chats: [SavedChat]) {
        self.chats = chats
    }

    mutating func show(_ matches: Set<UUID>, for searched: String) {
        guard searched == needle else { return }
        self.matches = matches
    }

    mutating func remove(_ id: UUID) {
        chats?.removeAll { $0.id == id }
    }

    /// Nil when the surrounding task was cancelled.
    static func matches(for needle: String, in chats: [SavedChat]) async -> Set<UUID>? {
        guard !needle.isEmpty else { return Set(chats.map(\.id)) }
        let workers = ChatArchive.readers
        let matches = await withTaskGroup(of: [UUID].self) { group in
            for worker in 0..<workers {
                group.addTask {
                    var found: [UUID] = []
                    for index in stride(from: worker, to: chats.count, by: workers) {
                        guard !Task.isCancelled else { break }
                        autoreleasepool {
                            if chats[index].contains(needle) { found.append(chats[index].id) }
                        }
                    }
                    return found
                }
            }
            return await group.reduce(into: Set<UUID>()) { $0.formUnion($1) }
        }
        return Task.isCancelled ? nil : matches
    }
}

extension SavedChat {
    fileprivate func contains(_ needle: String) -> Bool {
        title.localizedCaseInsensitiveContains(needle)
            || entries.contains { $0.text.localizedCaseInsensitiveContains(needle) }
    }
}
