import Testing

@testable import DShift

struct MessageSegmentTests {
    @Test func splitsFencedCode() {
        let text = "Here:\n```swift\nlet a = 1\n```\nDone."
        #expect(MessageSegment.split(text) == [.prose("Here:"), .code("let a = 1"), .prose("Done.")])
    }

    @Test func keepsUnclosedFenceWhileStreaming() {
        #expect(MessageSegment.split("Look:\n```\n┌──┐") == [.prose("Look:"), .code("┌──┐")])
    }

    @Test(arguments: [
        ("```npm```", [MessageSegment.code("npm")]),
        ("```npm install```", [.code("npm install")]),
        ("```\nx = 1\n```", [.code("x = 1")]),
        ("```sh\na\n```\n\n```sh\nb\n```", [.code("a"), .code("b")]),
        ("", []),
        ("\n\n", []),
    ])
    func handlesFenceEdgeCases(_ text: String, _ expected: [MessageSegment]) {
        #expect(MessageSegment.split(text) == expected)
        var streamed = MarkdownCache()
        for character in text { streamed.append(String(character)) }
        streamed.finalize()
        #expect(streamed.segments == RenderedSegment.render(text))
    }

    /// The language arrives before the code, and must not flash up as code itself.
    @Test func hidesTheLanguageNameWhileItStreamsIn() {
        #expect(MessageSegment.split("Look:\n```swi") == [.prose("Look:"), .code("")])
    }

    @Test func plainTextIsOneSegment() {
        #expect(MessageSegment.split("just text") == [.prose("just text")])
    }
}
