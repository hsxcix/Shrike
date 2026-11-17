import Foundation

/// One finished (or running) task. Replaces chat history: follow-ups get cards, not transcripts.
struct TaskCard: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case routing, running, done, failed, cancelled }

    var id: String
    var topic: String
    var createdAt: Date
    var prompt: String
    var status: Status = .routing

    // Filled from the executor's shrike-card block
    var title: String = ""
    var result: String = ""
    var changed: [String] = []
    var decisions: [String] = []
    var open: [String] = []

    var answer: String = ""            // full final answer (markdown), card block stripped
    var follows: [String] = []         // card IDs used as context
    var steps: [String] = []           // tool-use progress lines
    var model: String = ""
    var sessionID: String = ""
    var costUSD: Double = 0
    var router: String = ""            // which router decided the topic
    var lane: String = ""              // light / full (escalated: "light→full")
    var tier: String = ""              // chosen model tier (haiku / sonnet / opus)
    var tierSource: String = ""        // router / follow-up / @override / env
    var tokens: Int = 0                // total input + output tokens incl. cache
    var raw: String = ""               // path to raw transcript (jsonl)

    var isRunning: Bool { status == .routing || status == .running }

    /// One line for router candidates and context.
    var header: String {
        let t = title.isEmpty ? String(prompt.prefix(80)) : title
        return "\(id) [\(topic)] \(t)"
    }
}

struct Topic: Identifiable, Hashable {
    var slug: String
    var count: Int
    var lastActivity: Date?
    var id: String { slug }
    var displayName: String {
        slug == Topic.inbox ? "Inbox" : slug.replacingOccurrences(of: "-", with: " ").capitalized
    }
    static let inbox = "inbox"
}

enum Slug {
    static func make(_ s: String) -> String {
        let lowered = s.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let mapped = lowered.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let collapsed = String(mapped).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? Topic.inbox : String(collapsed.prefix(40))
    }
}

// Tolerant decoding: cards written by older versions lack newer fields. Missing keys
// fall back to defaults instead of making the whole card unreadable.
extension TaskCard {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        topic = try c.decodeIfPresent(String.self, forKey: .topic) ?? Topic.inbox
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date.distantPast
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .done
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        result = try c.decodeIfPresent(String.self, forKey: .result) ?? ""
        changed = try c.decodeIfPresent([String].self, forKey: .changed) ?? []
        decisions = try c.decodeIfPresent([String].self, forKey: .decisions) ?? []
        open = try c.decodeIfPresent([String].self, forKey: .open) ?? []
        answer = try c.decodeIfPresent(String.self, forKey: .answer) ?? ""
        follows = try c.decodeIfPresent([String].self, forKey: .follows) ?? []
        steps = try c.decodeIfPresent([String].self, forKey: .steps) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
        costUSD = try c.decodeIfPresent(Double.self, forKey: .costUSD) ?? 0
        router = try c.decodeIfPresent(String.self, forKey: .router) ?? ""
        lane = try c.decodeIfPresent(String.self, forKey: .lane) ?? ""
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens) ?? 0
        tier = try c.decodeIfPresent(String.self, forKey: .tier) ?? ""
        tierSource = try c.decodeIfPresent(String.self, forKey: .tierSource) ?? ""
        raw = try c.decodeIfPresent(String.self, forKey: .raw) ?? ""
    }
}
