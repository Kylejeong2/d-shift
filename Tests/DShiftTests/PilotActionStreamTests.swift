import Foundation
import Testing

@testable import DShift

struct PilotActionStreamTests {
    private static let sample = #"""
        { "note" : "actions [{ \"x\" }]", "meta": {"actions": [{"do": "look"}]},
          "actions" : [ {"do":"type","text":"a } ] \" \\ {é👩‍👩‍👧 \ud83d\ude00"},
          {"do":"press","element":7,"extra":{"list":[{"a":1},[2]]}} , {"do":"nope"},{"do":"look"} ],
          "after": [{"do":"look"}] }
        """#

    private static let expected: [Result<PilotAction, PilotError>] = [
        .success(.type("a } ] \" \\ {é👩‍👩‍👧 😀")),
        .success(.press(element: 7)),
        .failure(.invalidAction("unknown action \"nope\"")),
        .success(.look),
    ]

    @Test func everySplitGivesTheSameActions() {
        let scalars = Array(Self.sample.unicodeScalars)
        for split in 0...scalars.count {
            var stream = PilotActionStream()
            var results = stream.append(Self.text(scalars[..<split]))
            results += stream.append(Self.text(scalars[split...]))
            #expect(results == Self.expected, "split at \(split)")
            #expect(stream.finish(Self.sample).isEmpty)
        }
    }

    @Test func oneScalarAtATimeGivesTheSameActions() {
        var stream = PilotActionStream()
        let results = Self.sample.unicodeScalars.flatMap { stream.append(String($0)) }
        #expect(results == Self.expected)
    }

    @Test func actionIsReturnedWhenItsObjectCloses() {
        var stream = PilotActionStream()
        #expect(stream.append(#"{"actions":[{"do":"look""#).isEmpty)
        #expect(stream.append("}") == [.success(.look)])
        #expect(stream.append(#",{"do":"key","keys":"cmd+s"}"#) == [.success(.key("cmd+s"))])
    }

    @Test func finishReturnsOnlyWhatWasNotEmitted() {
        let full = #"{"actions":[{"do":"look"},{"do":"clear_annotations"}]}"#
        var partial = PilotActionStream()
        #expect(partial.append(#"{"actions":[{"do":"look"},{"do":"#) == [.success(.look)])
        #expect(partial.finish(full) == [.success(.clearAnnotations)])
        #expect(partial.finish(full).isEmpty)

        var untouched = PilotActionStream()
        #expect(untouched.finish(full) == [.success(.look), .success(.clearAnnotations)])
    }

    @Test func finishReportsUnusableArguments() {
        for full in ["", #"{"actions":[{"do":"look"}"#, "{}", #"{"actions":["look"]}"#] {
            var stream = PilotActionStream()
            let results = stream.finish(full)
            #expect(results.count == 1)
            #expect(throws: PilotError.self) { try results.first?.get() }
        }
    }

    private static func text(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var text = String.UnicodeScalarView()
        text.append(contentsOf: scalars)
        return String(text)
    }
}
