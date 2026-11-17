import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var cards: [TaskCard] = []
    @Published var selectedTopic: String? = Topic.all
    @Published var claudeProblem: String?
    @Published var routerStatus = ""

    @Published var model = UserDefaults.standard.string(forKey: "model") ?? "default" {
        didSet { UserDefaults.standard.set(model, forKey: "model") }
    }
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

    func submit(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        let hint = (selectedTopic == Topic.all) ? nil : selectedTopic
        var card = TaskCard(id: uniqueID(), topic: hint ?? Topic.inbox, createdAt: Date(), prompt: prompt)
        card.raw = store.rawURL(id: card.id).path
        cards.append(card)
        let id = card.id
        Task { await process(id: id, hint: hint) }
    }

    private func uniqueID() -> String {
        var id = Store.newID()
        var n = 2
        while cards.contains(where: { $0.id == id }) { id = Store.newID() + "-\(n)"; n += 1 }
        return id
    }

    private func process(id: String, hint: String?) async {
        guard let card = cards.first(where: { $0.id == id }) else { return }
        let history = cards.filter { !$0.isRunning && $0.id != id }
        let topicSlugs = topics.map(\.slug)

        // 1. Route
        var decision: RouteDecision
        do {
            let router: Router = AppleRouter.isAvailable ? AppleRouter() : FallbackRouter()
            decision = try await router.route(prompt: card.prompt, hint: hint, topics: topicSlugs, candidates: history)
        } catch {
            decision = try! await FallbackRouter().route(prompt: card.prompt, hint: hint, topics: topicSlugs, candidates: history)
            decision.router = "fallback (\(error.localizedDescription))"
        }
        // Always include the latest card of the chosen topic: cheap, and it makes short follow-ups work.
        // Not for the inbox, which mixes unrelated one-offs.
        if decision.topic != Topic.inbox, let last = history.last(where: { $0.topic == decision.topic }), !decision.cardIDs.contains(last.id) {
            decision.cardIDs.append(last.id)
        }
        store.logRouting(["id": id, "prompt": card.prompt, "hint": hint ?? "", "router": decision.router,
                          "topic": decision.topic, "cardIDs": decision.cardIDs,
                          "candidates": history.suffix(12).map(\.id)])

        let contextCards = history.filter { decision.cardIDs.contains($0.id) }
        update(id) {
            $0.topic = decision.topic
            $0.follows = decision.cardIDs
            $0.router = decision.router
            $0.status = .running
        }
        if selectedTopic != Topic.all { selectedTopic = decision.topic }

        // 2. Build context and run
        let builder = ContextBuilder(store: store)
        let request = ExecutorRequest(
            prompt: builder.build(prompt: card.prompt, topic: decision.topic, cards: contextCards),
            systemAppend: ContextBuilder.systemAppend,
            model: model == "default" ? nil : model,
            permissionMode: permissionMode,
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser,
            rawLog: store.rawURL(id: id))
        let executor = ClaudeCLIExecutor()
        executors[id] = executor
        do {
            try await executor.run(request) { [weak self] event in
                Task { @MainActor in self?.handle(event, for: id) }
            }
        } catch {
            update(id) { $0.status = .failed; $0.answer = error.localizedDescription }
        }
        executors[id] = nil
        // Let queued event updates land before persisting
        try? await Task.sleep(for: .milliseconds(200))
        if let final = cards.first(where: { $0.id == id }) {
            store.save(final)
            store.appendLog(final)
        }
    }

    /// Headless pipeline test: `Shrike --selftest "<prompt>" [data dir]`. Prints the card JSON.
    static func runSelfTest(prompt: String, root: URL?) async {
        let state = AppState(store: root.map { Store(root: $0) } ?? Store())
        print("router:", state.routerStatus)
        print("claude:", state.claudeProblem ?? "ok (or not checked yet)")
        state.submit(prompt)
        while state.cards.last?.isRunning == true { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .milliseconds(400))
        if let c = state.cards.last, let data = try? JSONEncoder.pretty.encode(c) {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    private func handle(_ event: ExecutorEvent, for id: String) {
        switch event {
        case .started(let session, let model):
            update(id) { $0.sessionID = session; $0.model = model }
        case .step(let line):
            update(id) { $0.steps.append(line) }
        case .finished(let answer, let isError, let cost):
            let (text, fields) = ContextBuilder.parseCard(from: answer)
            update(id) { c in
                c.costUSD = cost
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
