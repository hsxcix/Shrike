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
