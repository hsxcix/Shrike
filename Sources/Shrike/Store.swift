import Foundation

/// Plain-file storage in ~/Documents/Shrike. Everything is readable and rebuildable.
final class Store {
    let root: URL
    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Default data dir: visible user files, so ~/Documents (not hidden ~/Library).
    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/Shrike")

    init(root: URL = Store.defaultRoot) {
        self.root = root
        for dir in ["memory/topics", "cards", "log", "raw", "routing", "workspace"] {
            try? fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        let core = root.appendingPathComponent("memory/core.md")
        if !fm.fileExists(atPath: core.path) {
            try? """
            # Core memory

            Facts about the user that Shrike adds to every task.
            Note: Claude Code already loads ~/.claude/CLAUDE.md on its own,
            so only put things here that are specific to Shrike.

            """.write(to: core, atomically: true, encoding: .utf8)
        }
    }

    var workspace: URL { root.appendingPathComponent("workspace") }

    // MARK: Cards

    func cardURL(_ card: TaskCard) -> URL {
        let parts = card.id.split(separator: "-")   // yyyy-MM-dd-HHmmss
        let dir = root.appendingPathComponent("cards/\(parts[0])/\(parts[1])")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(card.id).json")
    }

    func rawURL(id: String) -> URL { root.appendingPathComponent("raw/\(id).jsonl") }

    func save(_ card: TaskCard) {
        guard let data = try? encoder.encode(card) else { return }
        try? data.write(to: cardURL(card), options: .atomic)
    }

    func loadCards() -> [TaskCard] {
        guard let e = fm.enumerator(at: root.appendingPathComponent("cards"), includingPropertiesForKeys: nil) else { return [] }
        var cards: [TaskCard] = []
        for case let url as URL in e where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url), var card = try? decoder.decode(TaskCard.self, from: data) {
                if card.isRunning { card.status = .cancelled }   // app quit mid-task
                cards.append(card)
            }
        }
        return cards.sorted { $0.createdAt < $1.createdAt }
    }

    static func newID(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: date)
    }

    // MARK: Memory & log

    func read(_ relative: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)) ?? ""
    }

    func topicMemory(_ slug: String) -> String { read("memory/topics/\(slug).md") }

    func appendLog(_ card: TaskCard) {
        let day = String(card.id.prefix(10))
        let time = String(card.id.dropFirst(11).prefix(4))
        let line = "- \(time.prefix(2)):\(time.suffix(2)) [\(card.topic)] \(card.title.isEmpty ? card.prompt.prefix(80) : Substring(card.title)) → \(card.status.rawValue) (\(card.id))\n"
        append(line, to: root.appendingPathComponent("log/\(day).md"))
    }

    func recentLogLines(_ n: Int, excluding cardIDs: Set<String>) -> [String] {
        let dir = root.appendingPathComponent("log")
        let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
        let suffixes = cardIDs.map { " (\($0))" }
        var lines: [String] = []
        for file in files.reversed() {
            let text = (try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)) ?? ""
            let day = text.split(separator: "\n").filter { line in
                !suffixes.contains(where: line.hasSuffix)
            }
            lines = day.map(String.init) + lines
            if lines.count >= n { break }
        }
        return Array(lines.suffix(n))
    }

    func logRouting(_ entry: [String: Any]) {
        let month = String(Store.newID().prefix(7))
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        append(line + "\n", to: root.appendingPathComponent("routing/\(month).jsonl"))
    }

    func append(_ text: String, to url: URL) {
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
