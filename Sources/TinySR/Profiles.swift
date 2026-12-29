import Foundation

struct VocabularyEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var term: String
    var spoken = ""
    var enabled = true
}

struct AppProfile: Codable, Equatable, Sendable {
    var terms: [VocabularyEntry] = []
    var technical: Bool?
    var finishedPhrases: Bool?
    var russianWeight: Float?
    var englishWeight: Float?

    func weight(_ language: Language) -> Float {
        language == .russian ? russianWeight ?? 1.3 : englishWeight ?? 0.5
    }

    var context: String {
        var seen = Set<String>()
        return terms.filter(\.enabled).map(\.term).filter {
            !$0.isEmpty && seen.insert($0.lowercased()).inserted
        }.joined(separator: " ")
    }
}

struct Profiles: Codable, Equatable, Sendable {
    static let presets = ["com.superlogical.rex", "com.jetbrains.goland", "com.apple.Safari",
                          "com.google.Chrome", "com.apple.MobileSMS", "com.tinyspeck.slackmacgap"]
    var defaults = AppProfile()
    var applications = Dictionary(uniqueKeysWithValues: presets.map { ($0, AppProfile()) })

    func resolved(for bundle: String?) -> AppProfile {
        guard let bundle, var profile = applications[bundle] else { return defaults }
        profile.terms += defaults.terms
        profile.technical = profile.technical ?? defaults.technical
        profile.finishedPhrases = profile.finishedPhrases ?? defaults.finishedPhrases
        profile.russianWeight = profile.russianWeight ?? defaults.russianWeight
        profile.englishWeight = profile.englishWeight ?? defaults.englishWeight
        return profile
    }

    static var location: URL {
        URL.applicationSupportDirectory.appending(path: "TinySR/Profiles.json")
    }

    static func read(from url: URL = location) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func save(to url: URL = location) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
