import Foundation
import Testing

@testable import DShift

struct HistorySearchTests {
    private static func chat(_ title: String, _ texts: String...) -> SavedChat {
        ChatArchiveTestFixture.makeChat(title: title, entries: texts.map { SavedChat.Entry(kind: .tool, text: $0) })
    }

    @Test func matchesTitlesAndEveryEntryIgnoringCase() async {
        let title = Self.chat("Trip to ZÜRICH", "packing")
        let lastEntry = Self.chat("Notes", "one", "two", "Flights to zürich")
        let miss = Self.chat("Zurich", "one")

        let matches = await HistorySearch.matches(for: "Zürich", in: [title, lastEntry, miss])

        #expect(matches == [title.id, lastEntry.id])
    }

    @Test func toolNamesAndAppsDoNotMatch() async {
        var chat = Self.chat("Notes", "one")
        chat.entries[0].toolName = "read_screen"

        #expect(await HistorySearch.matches(for: "read_screen", in: [chat]) == [])
        #expect(await HistorySearch.matches(for: "Xcode", in: [chat]) == [])
    }

    @Test func visibleChatsKeepTheirOrder() async throws {
        let chats = (0..<50).map { Self.chat($0.isMultiple(of: 3) ? "keep \($0)" : "drop \($0)") }
        var history = HistorySearch()
        history.load(chats)
        history.query = "  keep "

        let matches = try #require(await HistorySearch.matches(for: history.needle, in: chats))
        history.show(matches, for: history.needle)

        #expect(history.visible?.map(\.title) == chats.map(\.title).filter { $0.hasPrefix("keep") })
    }

    @Test func blankQueryShowsEverythingWithoutASearch() {
        let chats = [Self.chat("one"), Self.chat("two")]
        var history = HistorySearch()
        #expect(history.visible == nil)

        history.load(chats)
        history.query = "   "

        #expect(history.visible?.map(\.id) == chats.map(\.id))
    }

    @Test func previousMatchesStayUntilTheCurrentQueryHasResults() {
        let one = Self.chat("one")
        let two = Self.chat("two")
        var history = HistorySearch()
        history.load([one, two])
        history.query = "one"
        #expect(history.visible == nil)
        history.show([one.id], for: "one")

        history.query = "two"
        #expect(history.visible?.map(\.id) == [one.id])

        history.show([], for: "tw")
        #expect(history.visible?.map(\.id) == [one.id])

        history.show([two.id], for: "two")
        #expect(history.visible?.map(\.id) == [two.id])
    }

    @Test func cancelledSearchReturnsNothing() async {
        let chats = [Self.chat("one")]
        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await HistorySearch.matches(for: "one", in: chats)
        }
        #expect(await search.value == nil)
    }

    @Test func chatDeletedDuringASearchStaysDeleted() async throws {
        let deleted = Self.chat("one")
        let kept = Self.chat("one more")
        var history = HistorySearch()
        history.load([deleted, kept])
        history.query = "one"
        let matches = try #require(await HistorySearch.matches(for: "one", in: [deleted, kept]))
        #expect(matches.contains(deleted.id))

        history.remove(deleted.id)
        history.show(matches, for: "one")
        #expect(history.visible?.map(\.id) == [kept.id])

        history.query = ""
        #expect(history.visible?.map(\.id) == [kept.id])
    }
}
