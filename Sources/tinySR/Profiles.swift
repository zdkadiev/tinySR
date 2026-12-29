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
        location(in: URL.applicationSupportDirectory)
    }

    static func location(in root: URL) -> URL {
        let current = root.appending(path: "tinySR/Profiles.json")
        let previous = root.appending(path: "TinySR/Profiles.json")
        // A case-sensitive volume can contain both names. Keep an existing
        // profile file in place, preferring the current spelling if both exist.
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: previous.path) { return previous }
        return current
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

extension AppProfile {
    private static let builtins = [
        "гит статус": "git status", "пи девяносто пять": "p95",
        "сто двадцать миллисекунд": "120 мс", "постгрес кью эль": "PostgreSQL",
        "свифт ю ай": "SwiftUI", "пять процентов": "5%"
    ]

    /// Match only in the original text. Literal replacement strings can include
    /// dollar signs or backslashes and never become new input or key events.
    func formatted(_ text: String) -> String {
        var replacements: [String: String] = [:]
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
        for entry in terms where entry.enabled {
            let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.rangeOfCharacter(from: forbidden) == nil else { continue }
            let spoken = entry.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = (spoken.isEmpty ? term : spoken).lowercased()
            if replacements[key] == nil { replacements[key] = term }
        }
        let longer: (String, String) -> Bool = { $0.count > $1.count }
        var keys = replacements.keys.sorted(by: longer)
        if technical == true {
            keys += Self.builtins.keys.filter { replacements[$0] == nil }.sorted(by: longer)
            replacements.merge(Self.builtins) { user, _ in user }
        }
        guard !keys.isEmpty else { return text }
        let alternatives = keys.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let pattern = #"(?<![\p{L}\p{M}\p{N}_])(?:"# + alternatives + #")(?![\p{L}\p{M}\p{N}_])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        var result = ""
        var start = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let value = replacements[text[range].lowercased()] else { continue }
            result += text[start..<range.lowerBound] + value
            start = range.upperBound
        }
        return result + text[start...]
    }
}
