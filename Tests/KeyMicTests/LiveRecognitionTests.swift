import Foundation
import Testing
@testable import KeyMic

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
