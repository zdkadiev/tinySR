import Foundation
import Testing
@testable import tinySR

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

@Test func formattingIsOptionalLiteralAndNonrecursive() {
    var profile = AppProfile()
    let input = "Гит статус, пи девяносто пять, сто двадцать миллисекунд, постгрес кью эль, свифт ю ай, пять процентов."
    #expect(profile.formatted(input) == input)
    profile.technical = true
    #expect(profile.formatted(input) == "git status, p95, 120 мс, PostgreSQL, SwiftUI, 5%.")
    profile.terms = [.init(term: "git", spoken: "гит"), .init(term: "SwiftUI", spoken: "гит статус"),
                     .init(term: "NO", spoken: "SwiftUI"), .init(term: "bad\ncommand", spoken: "safe"),
                     .init(term: "PostgreSQL"), .init(term: "$1", spoken: "price")]
    #expect(profile.formatted("Гит статус гит агит гит_ safe postgresql price") == "SwiftUI git агит гит_ safe PostgreSQL $1")
}

@Test func preservesExistingProfileStorageAcrossCaseOnlyRename() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(Profiles.location(in: root).path.hasSuffix("/tinySR/Profiles.json"))
    var old = Profiles()
    old.defaults.terms = [.init(term: "PostgreSQL")]
    try old.save(to: root.appending(path: "TinySR/Profiles.json"))
    #expect(try Profiles.read(from: Profiles.location(in: root)) == old)
}
