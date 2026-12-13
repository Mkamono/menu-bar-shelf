import Foundation

// Item labels may include private data. Only sync app identifiers.
struct ShelfSettings: Codable, Equatable {
    var separateBar: [String]

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/menu-bar-shelf/config.json")

    static func load(from url: URL = url) throws -> Set<String> {
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard value.separateBar.allSatisfy(valid) else { throw CocoaError(.fileReadCorruptFile) }
        return Set(value.separateBar)
    }

    static func valid(_ id: String) -> Bool {
        !id.hasPrefix("com.apple.") && id != Bundle.main.bundleIdentifier &&
            id.range(of: #"^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil
    }

    static func save(_ ids: Set<String>, to url: URL = url) throws {
        guard ids.allSatisfy(valid) else { throw CocoaError(.fileWriteUnknown) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Self(separateBar: ids.sorted())) + Data([10])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
