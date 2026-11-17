import Foundation
import FoundationModels

/// How a task is executed.
/// light: no tools, Shrike's own short system prompt (~1k tokens of overhead).
/// full:  normal Claude Code with tools, CLAUDE.md, skills, MCP (~35k tokens of overhead).
enum Lane: String, Codable, CaseIterable {
    case light, full
}

struct RouteDecision {
    var topic: String
    var cardIDs: [String]
    var lane: Lane
    var router: String
}

protocol Router {
    var name: String { get }
    func route(prompt: String, hint: String?, topics: [String], candidates: [TaskCard]) async throws -> RouteDecision
}

/// On-device router with Apple Foundation Models (~4k token context: headers only).
/// Uses a dynamic schema because the @Generable macros need full Xcode.
struct AppleRouter: Router {
    let name = "apple-fm"

    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static var unavailableReason: String {
        switch SystemLanguageModel.default.availability {
        case .available: return ""
        case .unavailable(let reason): return "Apple Intelligence unavailable (\(reason))"
        @unknown default: return "Apple Intelligence unavailable"
        }
    }

    func route(prompt: String, hint: String?, topics: [String], candidates: [TaskCard]) async throws -> RouteDecision {
        let root = DynamicGenerationSchema(name: "Route", properties: [
            .init(name: "topic",
                  description: "Slug of the best matching existing topic, a short new lowercase slug if it clearly starts a new subject, or 'inbox' if unclear",
                  schema: .init(type: String.self)),
            .init(name: "cardIDs",
                  description: "IDs of earlier task cards this prompt continues or depends on; empty if none",
                  schema: .init(arrayOf: .init(type: String.self))),
            .init(name: "lane",
                  description: "'light' if it can be answered from knowledge and the given context alone; 'full' if it needs the user's files, apps, code, terminal, the web or current information",
                  schema: .init(type: String.self, guides: [.anyOf(["light", "full"])])),
        ])
        let schema = try GenerationSchema(root: root, dependencies: [])

        let instructions = """
        You route prompts in a personal assistant app. Prompts are grouped into topics.
        Pick the topic and the earlier task cards that are needed to understand the new prompt.
        Short follow-ups ("make it bigger", "do that again", "why?") usually continue the most recent card.
        Prefer an existing topic when the prompt is about the same subject.
        If no existing topic fits, create a new short lowercase slug that names the subject,
        for example an app or project name ("aiusagebar"), or an area of life ("job-applications", "taxes").
        Use "inbox" only for one-off questions without a lasting subject (quick facts, conversions).

        Also pick the lane:
        - light: questions, explanations, advice, brainstorming, writing or translating text
          that is fully given in the prompt. No access to anything outside the conversation.
        - full: anything that reads, creates or changes files, apps, code or settings on the
          computer, runs commands, or needs the web, today's news, prices or other current data.
          Follow-ups on earlier full-lane work (code changes, files) are full as well.
        If unsure, choose full.
        """
        let list = candidates.suffix(12).map { "- \($0.header)" }.joined(separator: "\n")
        let request = """
        Existing topics: \(topics.joined(separator: ", "))
        Currently selected topic: \(hint ?? "(nothing selected)")

        Recent task cards (oldest first):
        \(list.isEmpty ? "(none)" : list)

        New prompt: \(prompt.prefix(1500))
        """
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: request, schema: schema)
        var topic = Slug.make((try? response.content.value(String.self, forProperty: "topic")) ?? Topic.inbox)
        if ["none", "null", "unknown", "nothing-selected", "general", "misc"].contains(topic) { topic = Topic.inbox }
        let ids = (try? response.content.value([String].self, forProperty: "cardIDs")) ?? []
        let lane = Lane(rawValue: (try? response.content.value(String.self, forProperty: "lane")) ?? "full") ?? .full
        let known = Set(candidates.map(\.id))
        return RouteDecision(topic: topic, cardIDs: ids.filter(known.contains), lane: lane, router: name)
    }
}

/// Fallback without any model: selected topic (or inbox) + its latest card, lane by keywords.
struct FallbackRouter: Router {
    let name = "fallback"
    func route(prompt: String, hint: String?, topics: [String], candidates: [TaskCard]) async throws -> RouteDecision {
        let topic = hint ?? Topic.inbox
        let last = candidates.last { $0.topic == topic }
        return RouteDecision(topic: topic, cardIDs: last.map { [$0.id] } ?? [],
                             lane: Self.guessLane(prompt), router: name)
    }

    static func guessLane(_ prompt: String) -> Lane {
        let p = prompt.lowercased()
        let fullHints = ["~/", "/users/", ".swift", ".py", ".md", "file", "folder", "datei", "ordner", "code", "app",
                         "install", "build", "run ", "fix", "repo", "git", "terminal", "web", "search", "suche",
                         "today", "heute", "aktuell", "current", "latest", "news", "price", "preis", "open ", "öffne",
                         "gerade", "right now", "weather", "wetter", "add ", "create", "erstell", "script", "skript",
                         "my ", "mein", "lies ", "read "]
        return fullHints.contains { p.contains($0) } ? .full : .light
    }
}
