import Foundation
import Testing
@testable import TinySR

@Test func joinsPunctuationAcrossChunks() throws {
    var words = WordStream()
    try words.append(Data(#"[{"text":"Hello"},{"text":",","join":true}]"#.utf8))
    try words.append(Data(#"[{"text":"мир!"},{"text":"\n"},{"text":"Done.\r\n"}]"#.utf8))
    #expect(words.singleLine == "Hello, мир! Done.")
}

@Test func ignoresSilence() throws {
    let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".deps/models")
    let recognizer = Recognizer(models: models)
    for language in [Language.automatic, .english] {
        #expect(throws: SpeechError.noSpeech) {
            try recognizer.transcribe([Float](repeating: 0, count: 32_000), language: language)
        }
    }
}
