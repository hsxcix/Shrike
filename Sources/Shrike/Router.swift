import Foundation
import FoundationModels

/// How a task is executed.
/// light: no tools, Shrike's own short system prompt (~1k tokens of overhead).
/// full:  normal Claude Code with tools, CLAUDE.md, skills, MCP (~35k tokens of overhead).
enum Lane: String, Codable, CaseIterable {
    case light, full
}

/// Which Claude model a task gets. Ordered weakest to strongest.
enum ModelTier: String, Codable, CaseIterable, Comparable {
    case haiku, sonnet, opus
    var rank: Int { Self.allCases.firstIndex(of: self)! }
    static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}

struct RouteDecision {
    var topic: String
    var cardIDs: [String]
    var lane: Lane
    var model: ModelTier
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
            .init(name: "model",
                  description: "'haiku' for trivial tasks, 'sonnet' for normal tasks, 'opus' for hard or important tasks",
                  schema: .init(type: String.self, guides: [.anyOf(["haiku", "sonnet", "opus"])])),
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

        Also pick the model. The model is about how hard the thinking is, NOT about whether
        tools are needed. Simple tool tasks are not hard.
        - haiku: trivial tasks: quick facts, unit conversions, translating or fixing a sentence,
          opening an app, checking the time, weather, a price or the news, listing a folder,
          git status, installing a package.
        - sonnet: normal tasks: explanations, emails and short texts, advice, summaries,
          renaming or organizing files, small scripts, small code edits, web research.
        - opus: hard or important tasks: complex reasoning or analysis, multi-step work,
          writing or changing real code or apps, debugging, architecture and design decisions,
          important writing (job applications, official letters), anything with high stakes.
        If unsure between two models, choose the cheaper model: Shrike escalates to a stronger
        model automatically when the task turns out to need it. (This is only about the model;
        the lane rules above stay as they are.)
        """
        let list = candidates.suffix(12).map { "- \($0.header)" }.joined(separator: "\n")
        let examples = Self.examples(for: prompt, in: candidates)
        let request = """
        Existing topics: \(topics.joined(separator: ", "))
        Currently selected topic: \(hint ?? "(nothing selected)")
        \(examples.isEmpty ? "" : "\nSimilar earlier prompts and the decision that turned out right (follow these):\n" + examples + "\n")
        Recent task cards (oldest first):
        \(list.isEmpty ? "(none)" : list)

        New prompt: \(prompt.prefix(1500))
        """
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: request, schema: schema,
                                                 options: GenerationOptions(sampling: .greedy))
        var topic = Slug.make((try? response.content.value(String.self, forProperty: "topic")) ?? Topic.inbox)
        if ["none", "null", "unknown", "nothing-selected", "general", "misc"].contains(topic) { topic = Topic.inbox }
        let ids = (try? response.content.value([String].self, forProperty: "cardIDs")) ?? []
        let lane = Lane(rawValue: (try? response.content.value(String.self, forProperty: "lane")) ?? "full") ?? .full
        let model = ModelTier(rawValue: (try? response.content.value(String.self, forProperty: "model")) ?? "sonnet") ?? .sonnet
        let known = Set(candidates.map(\.id))
        var decision = RouteDecision(topic: topic, cardIDs: ids.filter(known.contains), lane: lane, model: model, router: name)
        // Guard against being pulled into an unrelated existing topic: no cards attached and no
        // shared words with anything in that topic → inbox.
        if decision.topic != Topic.inbox, decision.cardIDs.isEmpty {
            let topicCards = candidates.filter { $0.topic == decision.topic }
            if !topicCards.isEmpty {
                let topicWords = topicCards.reduce(Self.words(decision.topic.replacingOccurrences(of: "-", with: " "))) {
                    $0.union(Self.words($1.prompt + " " + $1.title))
                }
                if Self.words(prompt).isDisjoint(with: topicWords) {
                    decision.topic = Topic.inbox
                    decision.router += "+unrelated"
                }
            }
        }
        // The small model doesn't always follow examples: a very similar earlier prompt decides
        // lane and model directly (nearest neighbour on the user's own corrected history).
        // Uses what was learned from that card (outcome-corrected), not the raw earlier pick.
        if let (_, lesson, sim) = Self.nearest(prompt, in: candidates, k: 1).first, sim >= 0.35 {
            decision.lane = lesson.lane
            decision.model = lesson.tier
            decision.router += "+twin"
        }
        // Current information can't come from the model's knowledge: always full lane
        // (the small router sometimes misses this; a light run would only escalate anyway).
        if FallbackRouter.needsCurrentInfo(prompt) { decision.lane = .full }
        return decision
    }
}

extension AppleRouter {
    /// Few-shot examples from the user's own history: the most similar earlier prompts with the
    /// decision learned from them (user picks as is, router picks corrected by their outcome,
    /// see `Lesson`). Free and on-device; improves as Shrike gets used.
    static func examples(for prompt: String, in history: [TaskCard], k: Int = 4) -> String {
        nearest(prompt, in: history, k: k).map { card, lesson, _ in
            "- \"\(card.prompt.prefix(120))\" → topic=\(card.topic), lane=\(lesson.lane.rawValue), model=\(lesson.tier.rawValue)"
        }.joined(separator: "\n")
    }

    /// Most relevant earlier cards: similarity × trust weight of what was learned from them.
    static func nearest(_ prompt: String, in history: [TaskCard], k: Int = 4) -> [(TaskCard, Lesson, Double)] {
        let query = words(prompt)
        guard !query.isEmpty else { return [] }
        let ordered = history.sorted { $0.createdAt < $1.createdAt }
        return ordered.compactMap { card -> (TaskCard, Lesson, Double)? in
                guard let lesson = Lesson.from(card, history: ordered) else { return nil }
                let w = words(card.prompt)
                let sim = Double(query.intersection(w).count) / Double(max(1, query.union(w).count))
                return sim >= 0.15 ? (card, lesson, sim) : nil
            }
            .sorted { $0.2 * $0.1.weight > $1.2 * $1.1.weight }
            .prefix(k).map { $0 }
    }

    static func words(_ text: String) -> Set<String> {
        let stop: Set<String> = ["the", "and", "for", "you", "your", "with", "what", "how", "can", "this", "that",
                                 "der", "die", "das", "und", "ist", "ein", "eine", "mit", "für", "wie", "was", "mir"]
        return Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count > 2 && !stop.contains($0) })
    }
}

/// Fallback without any model: selected topic (or inbox) + its latest card, lane by keywords.
struct FallbackRouter: Router {
    let name = "fallback"
    func route(prompt: String, hint: String?, topics: [String], candidates: [TaskCard]) async throws -> RouteDecision {
        let topic = hint ?? Topic.inbox
        let last = candidates.last { $0.topic == topic }
        return RouteDecision(topic: topic, cardIDs: last.map { [$0.id] } ?? [],
                             lane: Self.guessLane(prompt), model: .sonnet, router: name)
    }

    static func needsCurrentInfo(_ prompt: String) -> Bool {
        let p = " " + prompt.lowercased() + " "
        return [" today", " heute", " news", "nachrichten", "weather", "wetter", " latest", " aktuell",
                " current", "right now", " gerade", " price", " preis", "stock", " kurs "].contains { p.contains($0) }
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
