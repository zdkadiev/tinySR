import Foundation
import Testing
@testable import tinySR

@Test func liveEventsReplacePartialsAndKeepCommittedSentences() throws {
    var stream = LiveWords()
    func consume(_ json: String) throws -> LiveText? { try stream.consume(Data(json.utf8)) }

    #expect(try consume(#"[{"type":"partial","open":[{"text":"Hello"}],"tail":[{"text":"work"}]}]"#)
        == LiveText(committed: "", visible: "Hello work"))
    #expect(try consume(#"[{"type":"partial","open":[{"text":"Hello"},{"text":"world"}],"tail":[]}]"#)
        == LiveText(committed: "", visible: "Hello world"))
    #expect(try consume(#"[{"type":"eou","at":1.2,"p":0.97}]"#) == nil)
    #expect(try consume(#"[{"type":"commit","words":[{"text":"Hello"},{"text":"world!"}]},{"type":"partial","open":[{"text":"Как"}],"tail":[{"text":"дела"}]}]"#)
        == LiveText(committed: "Hello world!", visible: "Hello world! Как дела"))
    #expect(try consume(#"[{"type":"commit","words":[{"text":"Как"},{"text":"дела"},{"text":"?","join":true}]},{"type":"partial","open":[],"tail":[]}]"#)
        == LiveText(committed: "Hello world! Как дела?", visible: "Hello world! Как дела?"))
    #expect(try consume("[]") == nil)
    #expect(try consume(#"[{"type":"replace","words":[{"text":"New\nline."}]}]"#)
        == LiveText(committed: "New line.", visible: "New line."))
    #expect(stream.final == "New line.")
}

@Test func invalidLiveEventFailsCleanly() {
    var words = LiveWords()
    #expect(throws: DecodingError.self) { try words.consume(Data("not json".utf8)) }
    #expect(words.final.isEmpty)
}

private func recognitionEvent(_ tokens: [String], from: Int = 0, commit: Bool = false) throws -> Data {
    let words: [[String: Any]] = tokens.enumerated().map { i, text in
        ["text": text, "start": Double(from + i) * 0.4, "end": Double(from + i + 1) * 0.4]
    }
    let event: [String: Any] = ["type": commit ? "commit" : "partial", commit ? "words" : "open": words]
    return try JSONSerialization.data(withJSONObject: [event])
}

@Test func appendOnlyWaitsForAgreementAndKeepsTheUncertainTail() throws {
    var stream = LiveWords(appendOnly: true)
    let first = try recognitionEvent(["One", "two", "three", "for", "five", "six"])
    #expect(try stream.consume(first) == nil)
    #expect(try stream.consume(first) == nil)
    let second = try recognitionEvent(["One", "two", "three", "four", "five", "six", "seven"])
    #expect(try stream.consume(second)?.committed == "One two three")
    let next = try recognitionEvent(["One", "two", "three", "four", "five", "six", "seven", "eight", "nine"])
    #expect(try stream.consume(next)?.committed == "One two three four five six")
    let commit = try recognitionEvent(["One", "two", "three", "four", "five", "six", "seven!"], commit: true)
    #expect(try stream.consume(commit)?.committed == "One two three four five six seven!")
    #expect(stream.final == "One two three four five six seven!")
}

@Test func appendOnlyDoesNotRepeatWordsAcrossALateSentenceBoundary() throws {
    var stream = LiveWords(appendOnly: true)
    let words = ["Hello.", "We", "go", "go", "to", "my", "house"]
    _ = try stream.consume(recognitionEvent(words))
    _ = try stream.consume(recognitionEvent(words + ["now"]))
    #expect(stream.final == "Hello. We go go to")
    _ = try stream.consume(recognitionEvent(["Hello."], commit: true))
    _ = try stream.consume(recognitionEvent(["We", "go", "go", "to", "my", "house", "now."], from: 1, commit: true))
    #expect(stream.final == "Hello. We go go to my house now.")
}

@Test func appendOnlyMatchesTheAudioBoundaryWhenEarlierWordsChange() throws {
    var stream = LiveWords(appendOnly: true)
    let first = ["I", "can't", "go", "to", "the", "shop"]
    _ = try stream.consume(recognitionEvent(first))
    _ = try stream.consume(recognitionEvent(first + ["today"]))
    #expect(stream.final == "I can't go to the")
    let final = #"[{"type":"commit","words":[{"text":"I","start":0,"end":0.4},{"text":"can","start":0.4,"end":0.5},{"text":"not","start":0.5,"end":0.8},{"text":"go","start":0.8,"end":1.2},{"text":"to","start":1.2,"end":1.6},{"text":"the","start":1.6,"end":2},{"text":"shop.","start":2,"end":2.4}]}]"#
    _ = try stream.consume(Data(final.utf8))
    #expect(stream.final == "I can't go to the shop.")
}

@Test func appendOnlyNeverPublishesTheSpeculativeTail() throws {
    var stream = LiveWords(appendOnly: true)
    for guess in ["changing", "changes", "changed"] {
        let partial = #" [{"type":"partial","open":[{"text":"Keep"},{"text":"waiting"}],"tail":[{"text":"one"},{"text":"two"},{"text":"three"},{"text":"\#(guess)"}]}]"#
        #expect(try stream.consume(Data(partial.utf8)) == nil)
    }
    #expect(stream.final.isEmpty)
    let final = try recognitionEvent(["Keep", "waiting."], commit: true)
    #expect(try stream.consume(final)?.committed == "Keep waiting.")
}

@Test func appendOnlyKeepsRepeatedWordsSeparatedByACommit() throws {
    var stream = LiveWords(appendOnly: true)
    let words = ["Go", "now", "go", "now", "to", "the", "store"]
    _ = try stream.consume(recognitionEvent(words))
    _ = try stream.consume(recognitionEvent(words + ["today"]))
    #expect(stream.final == "Go now go now to")
    _ = try stream.consume(recognitionEvent(["Go", "now", "go", "now", "to"], commit: true))
    _ = try stream.consume(recognitionEvent(["to", "the", "store."], from: 5, commit: true))
    #expect(stream.final == "Go now go now to to the store.")
}

@Test func appendOnlyReleasesStableWordsWithOneWordOfContext() throws {
    var stream = LiveWords(appendOnly: true)
    _ = try stream.consume(recognitionEvent(["Please", "open", "this"]))
    #expect(try stream.consume(recognitionEvent(["Please", "open", "the"]))?.committed == "Please open")
    _ = try stream.consume(recognitionEvent(["Please", "open", "the", "file."], commit: true))
    #expect(stream.final == "Please open the file.")
}

@Test func appendOnlyNeedsContextInBothPassesForEarlyDelivery() throws {
    var stream = LiveWords(appendOnly: true)
    _ = try stream.consume(recognitionEvent(["We", "can"]))
    #expect(try stream.consume(recognitionEvent(["We", "can", "go"])) == nil)
    #expect(try stream.consume(recognitionEvent(["We", "can", "leave"]))?.committed == "We can")
}

@Test func appendOnlyKeepsThreeWordsWhenTimingShifts() throws {
    var stream = LiveWords(appendOnly: true)
    let first = #"[{"type":"partial","open":[{"text":"We","start":0,"end":0.4},{"text":"can","start":0.4,"end":0.8},{"text":"go","start":0.8,"end":1.36},{"text":"home","start":1.36,"end":1.6},{"text":"soon","start":1.6,"end":2}]}]"#
    _ = try stream.consume(Data(first.utf8))
    #expect(try stream.consume(recognitionEvent(["We", "can", "go", "home", "today"]))?.committed == "We can")
    _ = try stream.consume(recognitionEvent(["We", "can", "stay", "here", "today."], commit: true))
    #expect(stream.final == "We can stay here today.")
}

@Test func appendOnlyRequiresTimingEvidenceForEarlyDelivery() throws {
    var stream = LiveWords(appendOnly: true)
    let first = #"[{"type":"partial","open":[{"text":"Just","end":0.4},{"text":"a","end":0.8},{"text":"test","end":1.2}]}]"#
    _ = try stream.consume(Data(first.utf8))
    #expect(try stream.consume(recognitionEvent(["Just", "a", "minute"])) == nil)
}

private func scoredPreview(_ text: String, scores: [Double], shift: Double = 0) throws -> Data {
    let words: [[String: Any]] = text.split(separator: " ").enumerated().map { index, token in
        let start = Double(index) * 0.4 + shift
        return ["text": String(token), "start": start, "end": start + 0.4]
    }
    let event: [String: Any] = ["type": "partial", "open": words, "scores": scores]
    return try JSONSerialization.data(withJSONObject: [event])
}

@Test func confidentWordsCanAdvanceDespiteMinorTimingDrift() throws {
    var stream = LiveWords(appendOnly: true)
    _ = try stream.consume(scoredPreview("One two three", scores: [0.95, 1, 0.2]))
    let next = try scoredPreview("One two four", scores: [1, 0.98, 0.1], shift: 0.16)
    #expect(try stream.consume(next)?.committed == "One two")
    // Scores for the already published prefix must not gate the next words.
    _ = try stream.consume(scoredPreview("One two four five six", scores: [0, 0, 1, 1, 0]))
    let last = try scoredPreview("One two four five seven", scores: [0, 0, 1, 1, 0], shift: 0.16)
    #expect(try stream.consume(last)?.committed == "One two four five")
}

@Test func earlyPublicationRequiresValidScoresInBothPasses() throws {
    for scores: [Double] in [[0.94, 1, 1], [1, 1], [1.01, 1, 1], []] {
        for firstIsWeak in [true, false] {
            var stream = LiveWords(appendOnly: true)
            _ = try stream.consume(scoredPreview("One two three", scores: firstIsWeak ? scores : [1, 1, 1]))
            let next = try scoredPreview("One two four", scores: firstIsWeak ? [1, 1, 1] : scores, shift: 0.16)
            #expect(try stream.consume(next) == nil)
        }
    }
}

@Test func confidenceCannotOverrideDisagreementOrLargeTimingShifts() throws {
    for (text, shift) in [("One too three", 0.0), ("One two three", 0.4), ("One two three", 0.0)] {
        var stream = LiveWords(appendOnly: true)
        _ = try stream.consume(scoredPreview("One two three", scores: [1, 1, 1]))
        #expect(try stream.consume(scoredPreview(text, scores: [1, 1, 1], shift: shift)) == nil)
    }
}

@Test func appendOnlyAdvancesOneStableWordAfterAnEstablishedPhrase() throws {
    var stream = LiveWords(appendOnly: true)
    _ = try stream.consume(recognitionEvent(["We", "can", "go"]))
    #expect(try stream.consume(recognitionEvent(["We", "can", "go", "now"]))?.committed == "We can")
    #expect(try stream.consume(recognitionEvent(["We", "can", "go", "home"]))?.committed == "We can go")
    #expect(try stream.consume(recognitionEvent(["We", "can", "go", "home"])) == nil)
    _ = try stream.consume(recognitionEvent(["We", "can", "go", "home."], commit: true))
    #expect(stream.final == "We can go home.")
}

@Test func appendOnlyStillHoldsAnUnstableSingleWord() throws {
    var stream = LiveWords(appendOnly: true)
    _ = try stream.consume(recognitionEvent(["I", "will", "see"]))
    _ = try stream.consume(recognitionEvent(["I", "will", "try", "a", "new", "way"]))
    #expect(stream.final == "I will")
    let next = try scoredPreview("I will try the other plan", scores: [], shift: 0.16)
    #expect(try stream.consume(next) == nil)
    #expect(stream.final == "I will")
}

@Test func firstTerminalWordRequiresTwoStablePasses() throws {
    var stream = LiveWords(appendOnly: true, earlyWord: true)
    #expect(try stream.consume(recognitionEvent(["We", "can"])) == nil)
    #expect(try stream.consume(recognitionEvent(["We", "can", "go"]))?.committed == "We")
    #expect(try stream.consume(recognitionEvent(["We", "can", "leave"]))?.committed == "We can")
}

@Test func speculativeEndDoesNotSwitchUntilMatchingCommit() throws {
    var words = LiveWords()
    _ = try words.consume(Data(#"[{"type":"eou","at":1.3,"p":0.92}]"#.utf8))
    #expect(words.takeBoundary() == nil)
    _ = try words.consume(Data(#"[{"type":"commit","words":[{"text":"Yes.","end":1.1}]}]"#.utf8))
    #expect(words.takeBoundary() == 1.3)
    #expect(words.takeBoundary() == nil)
    #expect(words.takeCommit() == "Yes.")
    #expect(words.final.isEmpty && words.frozenWords.isEmpty)
    _ = try words.consume(Data(#"[{"type":"eou","at":2.5,"p":0.4},{"type":"commit","words":[{"text":"No."}]}]"#.utf8))
    #expect(words.takeBoundary() == nil)
}
