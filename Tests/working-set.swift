import Foundation

@main
@MainActor
struct WorkingSetTests {
    static func main() async throws {
        try await discardsOutdatedPreview()
        try await enterStartsPreviewImmediately()
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        try await sendsAndLogsCorrectedCards(in: directory)
        print("Passed: stale preview, immediate preview, corrected executor context and routing log")
    }

    private static func discardsOutdatedPreview() async throws {
        let draft = TaskDraft()
        let first = DraftRequest(text: "Und der Benutzername?", selectedTopic: Topic.all)
        let second = DraftRequest(text: "Wie spät ist es?", selectedTopic: Topic.all)
        var resumeFirst: CheckedContinuation<Void, Never>?
        var firstReturned = false
        defer { resumeFirst?.resume() }

        draft.refresh(first, immediately: true) { request in
            await withCheckedContinuation { resumeFirst = $0 }
            firstReturned = true
            return preview(for: request, suggesting: ["first"])
        }
        try await waitFor("the first route to start") { resumeFirst != nil }

        draft.remove("first")
        draft.pin("older")
        draft.refresh(second) { request in preview(for: request, suggesting: ["second"]) }
        try await waitFor("the second preview") { draft.preview(for: second) != nil }

        resumeFirst?.resume()
        resumeFirst = nil
        try await waitFor("the first route to return") { firstReturned }
        try expect(draft.preview(for: first) == nil, "An outdated result replaced the preview")
        try expect(draft.preview(for: second)?.decision.cardIDs == ["second"], "The current preview was lost")
        let expected = [ContextCorrection(cardID: "first", action: .remove), ContextCorrection(cardID: "older", action: .pin)]
        try expect(draft.corrections == expected, "Editing the draft lost the pin or removal")
    }

    private static func enterStartsPreviewImmediately() async throws {
        let draft = TaskDraft()
        let request = DraftRequest(text: "Und der Benutzername?", selectedTopic: Topic.all)
        var ranDebouncedRoute = false

        draft.refresh(request) { request in
            ranDebouncedRoute = true
            return preview(for: request, suggesting: [])
        }
        draft.refresh(request, immediately: true) { request in preview(for: request, suggesting: ["recent"]) }

        try await waitFor("the immediate preview") { draft.preview(for: request) != nil }
        try expect(!ranDebouncedRoute, "Enter did not supersede the pending debounce")
        try expect(draft.preview(for: request)?.decision.cardIDs == ["recent"], "The immediate preview was lost")
    }

    private static func sendsAndLogsCorrectedCards(in directory: URL) async throws {
        try expect(ClaudeCLIExecutor.locate()?.path == ProcessInfo.processInfo.environment["SHRIKE_CLAUDE"],
                   "This test must run against the fake Claude executable")

        let store = Store(root: directory)
        let older = card(time: 1, topic: "setup", title: "Pinned account notes")
        let related = card(time: 2, topic: "account", title: "Suggested account details")
        let latest = card(time: 3, topic: "account", title: "Excluded latest card")
        for card in [older, related, latest] {
            store.save(card)
            store.appendLog(card)
        }

        let state = AppState(store: store)
        let draft = TaskDraft()
        let request = DraftRequest(text: "@haiku Und der Benutzername?", selectedTopic: "account")
        let preview = preview(for: request, suggesting: [latest.id, related.id])
        let original = WorkingSet(suggestedIDs: preview.decision.cardIDs, corrections: [], history: state.contextHistory)
        try expect(original.cards.map(\.id) == [related.id, latest.id], "The router's suggestion is missing from the preview")
        draft.remove(latest.id)
        draft.pin(older.id)
        let context = WorkingSet(suggestedIDs: preview.decision.cardIDs, corrections: draft.corrections, history: state.contextHistory)
        try expect(context.cards.map(\.id) == [older.id, related.id], "The corrected preview has the wrong cards")

        let id = state.submit(preview, context: context)
        draft.reset()
        try await waitFor("the saved card") { state.savedIDs.contains(id) }
        guard let saved = store.loadCards().first(where: { $0.id == id }) else { throw Failure("Card was not saved") }
        try expect(saved.status == .done && saved.tier == "haiku", "Fake Claude task did not finish on the requested tier")
        try expect(saved.prompt == "Und der Benutzername?", "The model override remained in the prompt")
        try expect(saved.follows == [older.id, related.id], "The saved card differs from the corrected preview")

        let input = try String(contentsOf: directory.appendingPathComponent("fakeclaude-last-prompt.txt"), encoding: .utf8)
        try expect(input.contains(older.result) && input.contains(related.result), "The executor prompt is missing a selected card")
        try expect(!input.contains(latest.title) && !input.contains(latest.id), "The executor prompt includes the removed card")

        let log = store.read("routing/\(id.prefix(7)).jsonl")
        let entry = try JSONSerialization.jsonObject(with: Data(log.utf8)) as? [String: Any] ?? [:]
        try expect(entry["suggestedCardIDs"] as? [String] == [latest.id, related.id], "The original suggestion was not logged")
        try expect(entry["cardIDs"] as? [String] == saved.follows, "The routing log and saved card disagree")
        let expected = [["cardID": latest.id, "action": "remove"], ["cardID": older.id, "action": "pin"]]
        try expect(entry["contextCorrections"] as? [[String: String]] == expected, "The routing log is missing the corrections")
    }

    private static func preview(for request: DraftRequest, suggesting ids: [String]) -> RoutePreview {
        let decision = RouteDecision(topic: request.hint ?? Topic.inbox, cardIDs: ids, lane: .light, model: .haiku, router: "test")
        return RoutePreview(request: request, decision: decision, modelContextIDs: Set(ids), candidateIDs: ids)
    }

    private static func card(time: Int, topic: String, title: String) -> TaskCard {
        let date = Date(timeIntervalSinceReferenceDate: TimeInterval(time))
        var card = TaskCard(id: Store.newID(date), topic: topic, createdAt: date, prompt: title, status: .done)
        card.title = title
        card.result = "Result for \(title)"
        card.answer = "Full answer for \(title)"
        return card
    }

    private static func waitFor(_ description: String, until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while !condition() {
            guard clock.now < deadline else { throw Failure("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
