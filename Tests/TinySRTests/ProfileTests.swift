import Foundation
import Testing
@testable import TinySR

@Test func profileInheritsAndMergesOnlyEnabledTerms() throws {
    var profiles = Profiles()
    profiles.defaults = AppProfile(terms: [.init(term: "PostgreSQL"), .init(term: "Redis")],
                                   technical: true, russianWeight: 1.1)
    profiles.applications["example"] = AppProfile(terms: [.init(term: "REDIS"), .init(term: "Git", enabled: false)],
                                                 technical: false, finishedPhrases: true)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try profiles.save(to: url)
    let loaded = try Profiles.read(from: url)
    #expect(loaded == profiles)
    #expect(loaded.resolved(for: "unknown") == profiles.defaults)
    let app = loaded.resolved(for: "example")
    #expect(app.technical == false)
    #expect(app.finishedPhrases == true)
    #expect(app.context == "REDIS PostgreSQL")
    #expect(app.weight(.russian) == 1.1)
    #expect(app.weight(.english) == 0.5)
    try Profiles().save(to: url)
    #expect(try Profiles.read(from: url).defaults.context.isEmpty)
}
