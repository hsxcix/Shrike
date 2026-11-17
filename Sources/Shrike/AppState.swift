import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var cards: [TaskCard] = []
    @Published var selectedTopic: String? = Topic.all
    @Published var claudeProblem: String?
    @Published var routerStatus = ""
    /// Context cards briefly highlighted after clicking a card's context chip.
    @Published var highlighted: Set<String> = []
    /// Card the timeline should scroll to (set by the context chip).
    @Published var jumpTarget: String?

    func showContext(of card: TaskCard) {
        let ids = card.follows.filter { id in cards.contains { $0.id == id } }
        guard let first = ids.first else { return }
        // Context can live in another topic: switch to All so the cards are visible
        if !visibleCards.contains(where: { $0.id == first }) { selectedTopic = Topic.all }
        highlighted = Set(ids)
        jumpTarget = first
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.highlighted == Set(ids) { self?.highlighted = [] }
        }
    }
    private(set) var savedIDs: Set<String> = []

    /// Model is decided by the router; "@opus" etc. at the start of a prompt overrides it.
    /// Only the selftest can force one here (SHRIKE_MODEL).
    var modelOverride: ModelTier?

    /// Engine menu: "auto" (Apple Intelligence routes to Claude), "local" (answer on-device only),
    /// or a fixed Claude model ("haiku" / "sonnet" / "opus"). "@opus" in a prompt still wins.
    @Published var engine = UserDefaults.standard.string(forKey: "engine") ?? "auto" {
        didSet { UserDefaults.standard.set(engine, forKey: "engine") }
    }
    /// Lane is decided by the router (Apple Intelligence). Only the selftest can force one.
    var laneMode = "auto"
    @Published var permissionMode = UserDefaults.standard.string(forKey: "permissionMode") ?? "auto" {
        didSet { UserDefaults.standard.set(permissionMode, forKey: "permissionMode") }
    }

    let store: Store
    private var executors: [String: Executor] = [:]

    init(store: Store = Store()) {
        self.store = store
        cards = store.loadCards()
        routerStatus = AppleRouter.isAvailable ? "Router: Apple Intelligence" : "Router: fallback · \(AppleRouter.unavailableReason)"
        Task { await recheckClaude() }
    }

    func recheckClaude() async {
        claudeProblem = await Task.detached { await ClaudeCLIExecutor.checkLogin() }.value
    }

    // MARK: Topics

    var topics: [Topic] {
        var byTopic: [String: Topic] = [Topic.inbox: Topic(slug: Topic.inbox, count: 0)]
        for c in cards {
            var t = byTopic[c.topic] ?? Topic(slug: c.topic, count: 0)
            t.count += 1
            t.lastActivity = max(t.lastActivity ?? c.createdAt, c.createdAt)
            byTopic[c.topic] = t
        }
        let inbox = byTopic.removeValue(forKey: Topic.inbox)!
        let rest = byTopic.values.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
        return [inbox] + rest
    }

    var visibleCards: [TaskCard] {
        guard let sel = selectedTopic, sel != Topic.all else { return cards }
        return cards.filter { $0.topic == sel }
    }

    // MARK: Submitting

    private func uniqueID() -> String {
        var id = Store.newID()
        var n = 2
        while cards.contains(where: { $0.id == id }) { id = Store.newID() + "-\(n)"; n += 1 }
        return id
    }

    var contextHistory: [TaskCard] { cards.filter { !$0.isRunning } }

    func prepareRoute(for request: DraftRequest) async -> RoutePreview {
        let history = contextHistory
        let topicSlugs = topics.map(\.slug)
        let (prompt, hint) = (request.prompt, request.hint)

        var decision: RouteDecision
        do {
            let router: Router = AppleRouter.isAvailable ? AppleRouter() : FallbackRouter()
            decision = try await router.route(prompt: prompt, hint: hint, topics: topicSlugs, candidates: history)
        } catch {
            decision = await FallbackRouter().route(prompt: prompt, hint: hint, topics: topicSlugs, candidates: history)
            decision.router = "fallback (\(error.localizedDescription))"
        }
        // Safety net for short follow-ups the small router misses ("make the second one funnier"):
        // a short prompt that refers back, within 30 minutes of the latest card, continues that card.
        if let latest = history.last, Self.looksLikeFollowUp(prompt),
           Date().timeIntervalSince(latest.createdAt) < 30 * 60, !decision.cardIDs.contains(latest.id) {
            decision.topic = latest.topic
            decision.cardIDs.append(latest.id)
            if latest.lane.hasSuffix("full") { decision.lane = .full }
            decision.router += "+followup"
        }
        // The small router sometimes attaches unrelated one-offs: keep only cards of the same topic
        // (inbox cards only when the task itself is in the inbox).
        let byID = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
        decision.cardIDs = decision.cardIDs.filter { id in
            guard let c = byID[id] else { return false }
            return c.topic == decision.topic || (c.topic != Topic.inbox && decision.topic != Topic.inbox)
        }
        let modelContextIDs = Set(decision.cardIDs)
        // The latest card in a named topic is also a suggestion, so it can be removed in the draft.
        if decision.topic != Topic.inbox, let last = history.last(where: { $0.topic == decision.topic }), !decision.cardIDs.contains(last.id) {
            decision.cardIDs.append(last.id)
        }
        return RoutePreview(request: request, decision: decision, modelContextIDs: modelContextIDs,
                            candidateIDs: history.suffix(12).map(\.id))
    }

    @discardableResult
    func submit(_ preview: RoutePreview, context: WorkingSet) -> String {
        let request = preview.request
        var decision = preview.decision
        let id = uniqueID()
        let cardIDs = context.cards.map(\.id)
        let ordered = contextHistory.sorted { $0.createdAt < $1.createdAt }

        // Same-topic cards the router picked or the user pinned can raise the model tier.
        var tierSource = "router"
        let threadTiers = context.cards.filter {
            $0.topic == decision.topic && (preview.modelContextIDs.contains($0.id) || context.isPinned($0.id))
        }
            .compactMap { Lesson.from($0, history: ordered)?.tier }
        if let strongest = threadTiers.max(), strongest > decision.model {
            decision.model = strongest
            tierSource = "follow-up"
        }
        if let forced = request.forcedModel { decision.model = forced; tierSource = "@override" }
        else if let forced = modelOverride { decision.model = forced; tierSource = "env" }
        else if let forced = ModelTier(rawValue: engine) { decision.model = forced; tierSource = "menu" }
        let local = engine == "local" && request.forcedModel == nil
        let routedLane = decision.lane
        if let forced = Lane(rawValue: laneMode) { decision.lane = forced }
        store.logRouting(["id": id, "prompt": request.prompt, "hint": request.hint ?? "", "router": decision.router,
                          "topic": decision.topic, "cardIDs": cardIDs, "suggestedCardIDs": decision.cardIDs,
                          "contextCorrections": context.corrections.map { ["cardID": $0.cardID, "action": $0.action.rawValue] },
                          "lane": routedLane.rawValue, "laneUsed": decision.lane.rawValue,
                          "model": decision.model.rawValue, "modelSource": tierSource, "engine": local ? "local" : "claude",
                          "candidates": preview.candidateIDs])

        var card = TaskCard(id: id, topic: decision.topic, createdAt: Date(), prompt: request.prompt, status: .running)
        card.raw = store.rawURL(id: id).path
        card.follows = cardIDs
        card.router = decision.router
        card.lane = local ? "local" : decision.lane.rawValue
        card.tier = local ? "" : decision.model.rawValue
        card.tierSource = local ? "menu" : tierSource
        cards.append(card)
        if selectedTopic != Topic.all { selectedTopic = decision.topic }

        let prompt = ContextBuilder(store: store).build(prompt: request.prompt, topic: decision.topic,
                                                        cards: context.cards, excluding: context.removedIDs)
        let mayEscalateModel = tierSource == "router" || tierSource == "follow-up"
        let lane = decision.lane, tier = decision.model
        Task { await execute(id: id, prompt: prompt, lane: lane, tier: tier, local: local, mayEscalateModel: mayEscalateModel) }
        return id
    }

    private func execute(id: String, prompt: String, lane initialLane: Lane, tier initialTier: ModelTier,
                         local: Bool, mayEscalateModel: Bool) async {
        var lane = initialLane
        var tier = initialTier
        // Only the router's own picks may escalate; an explicit user choice stays as is.
        while cards.contains(where: { $0.id == id && $0.status != .cancelled }) {
            let canGoUp = !local && mayEscalateModel && tier < .opus
            let request = ExecutorRequest(
                prompt: prompt,
                lane: lane,
                systemPrompt: (lane == .light ? ContextBuilder.lightSystemPrompt : ContextBuilder.fullSystemAppend)
                    + (canGoUp ? ContextBuilder.strongerNote : ""),
                model: tier.rawValue,
                permissionMode: permissionMode,
                workingDirectory: FileManager.default.homeDirectoryForCurrentUser,
                rawLog: store.rawURL(id: id))
            let executor: Executor = local ? AppleLocalExecutor() : ClaudeCLIExecutor()
            executors[id] = executor
            var finalAnswer = ""
            do {
                try await executor.run(request) { [weak self] event in
                    if case .finished(let answer, _, _, _) = event { finalAnswer = answer }
                    Task { @MainActor in self?.handle(event, for: id) }
                }
            } catch {
                update(id) { $0.status = .failed; $0.answer = error.localizedDescription }
            }
            let cancelled = cards.first { $0.id == id }?.status == .cancelled
            if canGoUp, !cancelled, finalAnswer.contains(ContextBuilder.strongerMarker) {
                tier = ModelTier.allCases[tier.rank + 1]
                try? await Task.sleep(for: .milliseconds(100))
                let newTier = tier
                update(id) {
                    $0.tier = newTier.rawValue
                    if !$0.tierSource.hasSuffix("+up") { $0.tierSource += "+up" }
                    $0.status = .running
                    $0.answer = ""
                    $0.steps.append("Needs a stronger model: escalated to \(newTier.rawValue.capitalized)")
                }
                store.logRouting(["id": id, "escalatedModel": newTier.rawValue])
                continue
            }
            if !local, lane == .light, !cancelled, finalAnswer.contains(ContextBuilder.escalateMarker) {
                lane = .full
                try? await Task.sleep(for: .milliseconds(100))
                update(id) {
                    $0.lane = "light→full"
                    $0.status = .running
                    $0.answer = ""
                    $0.steps.append("Needs tools: escalated to full lane")
                }
                store.logRouting(["id": id, "escalated": true])
                continue
            }
            break
        }
        executors[id] = nil
        // Let queued event updates land before persisting
        try? await Task.sleep(for: .milliseconds(200))
        if let final = cards.first(where: { $0.id == id }) {
            store.save(final)
            store.appendLog(final)
            savedIDs.insert(final.id)
        }
    }

    /// Headless pipeline test: `Shrike --selftest "<prompt>" [data dir]`. Prints the card JSON.
    static func runSelfTest(prompt: String, root: URL?) async {
        let state = AppState(store: root.map { Store(root: $0) } ?? Store())
        let env = ProcessInfo.processInfo.environment
        state.modelOverride = env["SHRIKE_MODEL"].flatMap(ModelTier.init(rawValue:))
        state.laneMode = env["SHRIKE_LANE"] ?? "auto"
        let savedEngine = state.engine
        defer { state.engine = savedEngine }   // never change the app's settings
        state.engine = env["SHRIKE_ENGINE"] ?? "auto"
        print("router:", state.routerStatus)
        print("claude:", state.claudeProblem ?? "ok (or not checked yet)")
        let request = DraftRequest(text: prompt, selectedTopic: state.selectedTopic)
        guard !request.prompt.isEmpty else { return }
        let preview = await state.prepareRoute(for: request)
        let context = WorkingSet(suggestedIDs: preview.decision.cardIDs, corrections: [], history: state.contextHistory)
        let id = state.submit(preview, context: context)
        while !state.savedIDs.contains(id) { try? await Task.sleep(for: .milliseconds(200)) }
        if let c = state.cards.first(where: { $0.id == id }), let data = try? JSONEncoder.pretty.encode(c) {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    static func looksLikeFollowUp(_ prompt: String) -> Bool {
        let words = prompt.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty, words.count <= 12 else { return false }
        let refs: Set<String> = ["it", "that", "this", "those", "these", "them", "one", "ones", "again", "more", "less",
            "shorter", "longer", "funnier", "better", "simpler", "instead", "also", "too", "why", "first", "second",
            "third", "last", "previous", "above", "same",
            "das", "es", "dies", "diese", "diesen", "den", "dem", "nochmal", "noch", "mehr", "weniger", "kürzer",
            "länger", "lustiger", "besser", "einfacher", "stattdessen", "auch", "warum", "wieso", "erste", "ersten",
            "zweite", "zweiten", "dritte", "dritten", "letzte", "letzten", "vorherige", "oben", "gleiche"]
        return words.contains { refs.contains($0) }
    }

    /// Route-only test: one prompt per stdin line, prints topic / lane / cards. No Claude calls.
    /// With a data dir, uses that history (topics, cards, few-shot examples).
    static func runRouteTest(root: URL?) async {
        let history = root.map { Store(root: $0).loadCards() } ?? []
        let topics = Array(Set([Topic.inbox] + history.map(\.topic))).sorted()
        if root != nil { print("history: \(history.count) cards, topics: \(topics.joined(separator: ", "))") }
        while let line = readLine() {
            let p = line.trimmingCharacters(in: .whitespaces)
            guard !p.isEmpty else { continue }
            let ex = AppleRouter.examples(for: p, in: history)
            if !ex.isEmpty { print("  examples:\n" + ex.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n")) }
            let d = (try? await AppleRouter().route(prompt: p, hint: nil, topics: topics, candidates: history))
            let fb = FallbackRouter.guessLane(p)
            print("\(d?.model.rawValue ?? "ERR")\t\(d?.lane.rawValue ?? "ERR")\tfallback=\(fb.rawValue)\t\(d?.topic ?? "")\t\(p)")
        }

    }

    private func handle(_ event: ExecutorEvent, for id: String) {
        switch event {
        case .started(let session, let model):
            update(id) { $0.sessionID = session; $0.model = model }
        case .step(let line):
            update(id) { $0.steps.append(line) }
        case .finished(let answer, let isError, let cost, let tokens):
            if answer.contains(ContextBuilder.escalateMarker) || answer.contains(ContextBuilder.strongerMarker) {
                update(id) { $0.costUSD += cost; $0.tokens += tokens }
                return
            }
            let (text, fields) = ContextBuilder.parseCard(from: answer)
            update(id) { c in
                c.costUSD += cost
                c.tokens += tokens
                c.answer = text
                if c.status == .cancelled { return }
                c.status = isError ? .failed : .done
                if let f = fields {
                    c.title = f["title"] as? String ?? ""
                    c.result = f["result"] as? String ?? ""
                    c.changed = f["changed"] as? [String] ?? []
                    c.decisions = f["decisions"] as? [String] ?? []
                    c.open = f["open"] as? [String] ?? []
                }
                if c.title.isEmpty { c.title = String(c.prompt.prefix(60)) }
            }
            if claudeProblem == nil, isError, answer.contains("Not logged in") {
                claudeProblem = "Claude Code is not logged in. Run `claude` in Terminal and log in with your Claude account."
            }
        }
    }

    func cancel(_ id: String) {
        update(id) { $0.status = .cancelled }
        executors[id]?.cancel()
    }

    // MARK: Editing

    /// Manual topic correction; logged as a training signal for the router.
    func move(_ id: String, to topic: String) {
        let slug = Slug.make(topic)
        guard let old = cards.first(where: { $0.id == id }), old.topic != slug else { return }
        update(id) { $0.topic = slug }
        store.logRouting(["id": id, "correction": true, "from": old.topic, "to": slug])
        if let c = cards.first(where: { $0.id == id }) { store.save(c) }
    }

    func delete(_ id: String) {
        guard let c = cards.first(where: { $0.id == id }), !c.isRunning else { return }
        try? FileManager.default.trashItem(at: store.cardURL(c), resultingItemURL: nil)
        cards.removeAll { $0.id == id }
    }

    private func update(_ id: String, _ change: (inout TaskCard) -> Void) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        change(&cards[i])
    }
}

extension Topic {
    static let all = "*"
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
