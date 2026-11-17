import Foundation

@main
@MainActor
struct WorkingSetTests {
    static func main() async {
        do {
            try await discardsOutdatedPreview()
            try await enterStartsPreviewImmediately()
            let directory = URL(fileURLWithPath: CommandLine.arguments[1])
            try appliesFollowUpToPreviewAndContext(in: directory)
            try await sendsAndLogsCorrectedCards(in: directory)
            print("Passed: draft routing, follow-up context, executor prompt and routing log")
            if CommandLine.arguments.count > 2 {
                try await evaluateFollowUps(at: CommandLine.arguments[2], in: directory)
            }
        } catch {
            fputs("\(error)\n", stderr)
            exit(1)
        }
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
        let newlyFinished = DraftRequest(text: second.prompt, selectedTopic: Topic.all, previousCardID: "newly-finished")
        try expect(draft.preview(for: newlyFinished) == nil, "A newly finished card should invalidate the same draft preview")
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

    private static func appliesFollowUpToPreviewAndContext(in directory: URL) throws {
        var previous = card(time: 1, topic: Topic.inbox, title: "Account access")
        let tail = "Full answer ending beyond the old excerpt limit."
        previous.answer = String(repeating: "Example sentence. ", count: 300) + tail
        previous.lane = "full"
        let newerPin = card(time: 2, topic: "notes", title: "Unrelated pinned card")
        let request = DraftRequest(text: "Und genauso für den anderen Account?", selectedTopic: Topic.all)
        let base = RouteDecision(topic: "other-account", cardIDs: [], lane: .light, model: .haiku, router: "test")
        let repeatTask = FollowUpAssessment(cardID: previous.id, kind: .repeatTask)
        let preview = AppState.makeRoutePreview(for: request, decision: base, history: [previous], followUp: repeatTask)
        try expect(preview.decision.cardIDs == [previous.id], "A confirmed reference across topics was dropped")
        try expect(preview.decision.topic == base.topic && preview.decision.lane == .full,
                   "A repeated task lost the new topic or the original tool requirements")

        let builder = ContextBuilder(store: Store(root: directory))
        let summary = builder.build(prompt: request.prompt, topic: base.topic, cards: [previous], excluding: [], followUp: repeatTask)
        try expect(summary.contains(previous.result) && !summary.contains("previous answer (verbatim)"),
                   "A repeated task should use the summary")
        let continuation = FollowUpAssessment(cardID: previous.id, kind: .continueTopic)
        let continued = builder.build(prompt: "Und der Benutzername?", topic: base.topic, cards: [previous], excluding: [], followUp: continuation)
        try expect(continued.contains(previous.result) && !continued.contains("previous answer (verbatim)"),
                   "A continuation should use the summary")

        let edit = FollowUpAssessment(cardID: previous.id, kind: .edit)
        let editPreview = AppState.makeRoutePreview(for: request, decision: base, history: [previous], followUp: edit)
        try expect(editPreview.decision.lane == .light && editPreview.decision.topic == previous.topic,
                   "A text revision should keep the previous topic without forcing tools")
        let rewrite = builder.build(prompt: "Das bitte kürzer", topic: previous.topic, cards: [previous, newerPin],
                                    excluding: [], followUp: edit)
        try expect(rewrite.contains(previous.answer) && rewrite.contains(tail) && !rewrite.contains(newerPin.answer),
                   "A revision should use the full answer from its target, even with a newer pin")
        let removed = builder.build(prompt: "Das bitte kürzer", topic: previous.topic, cards: [newerPin],
                                    excluding: [previous.id], followUp: edit)
        try expect(!removed.contains("previous answer (verbatim)"), "Removing the target should also remove its full answer")

        var sameTopic = base
        sameTopic.topic = newerPin.topic
        sameTopic.cardIDs = [newerPin.id]
        let independent = FollowUpAssessment(cardID: newerPin.id, kind: .independent)
        let standalone = AppState.makeRoutePreview(for: request, decision: sameTopic, history: [newerPin], followUp: independent)
        try expect(standalone.decision.cardIDs.isEmpty, "A rejected card reappeared through general routing or topic defaults")
        let fallback = AppState.makeRoutePreview(for: request, decision: sameTopic, history: [newerPin], followUp: nil)
        try expect(fallback.decision.cardIDs == [newerPin.id], "General routing should still work without the focused model")
    }

    private static func evaluateFollowUps(at path: String, in directory: URL) async throws {
        try expect(AppleRouter.isAvailable, AppleRouter.unavailableReason)
        let cases = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }
        let state = AppState(store: Store(root: directory))
        var mismatches = 0
        let clock = ContinuousClock()
        for line in cases {
            let fields = line.split(separator: "\t", maxSplits: 3).map(String.init)
            guard fields.count == 4, let minutes = Double(fields[1]), let expected = FollowUpKind(rawValue: fields[2]) else {
                throw Failure("Invalid eval case: \(line)")
            }
            let scene = fields[0]
            var previous = card(time: 1, topic: scene, title: "Account setup")
            previous.prompt = "Schau nach, wie ich mich bei der Nextcloud meiner Uni anmelde."
            previous.result = "Der Server ist cloud.uni.example. Für die Anmeldung brauchst du dein Uni-Konto."
            if scene == "transit" {
                previous.title = "Getting from the airport to central Berlin"
                previous.prompt = "How do I get from Berlin airport to the city center by train?"
                previous.result = "Take the airport express from BER to Berlin Hauptbahnhof."
            }
            previous.createdAt = Date().addingTimeInterval(-minutes * 60)
            state.cards = [previous]
            let request = DraftRequest(text: fields[3], selectedTopic: scene)
            let start = clock.now
            let route = await state.prepareRoute(for: request)
            let elapsed = start.duration(to: clock.now)
            let suggested = route.decision.cardIDs.contains(previous.id)
            let pass = route.followUp?.kind == expected && suggested == (expected != .independent)
            if !pass { mismatches += 1 }
            print("\(pass ? "PASS" : "FAIL")\t\(expected.rawValue) → \(route.followUp?.kind.rawValue ?? "unavailable")\t\(suggested ? "chip" : "no chip")\t\(elapsed)\t\(fields[3])")
        }
        print("Follow-up eval: \(cases.count - mismatches)/\(cases.count) passed")
        try expect(mismatches == 0, "\(mismatches) follow-up eval cases differed from the expected result")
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
        let decision = RouteDecision(topic: "account", cardIDs: [latest.id, related.id], lane: .light, model: .haiku, router: "test")
        let followUp = FollowUpAssessment(cardID: latest.id, kind: .continueTopic)
        let preview = AppState.makeRoutePreview(for: request, decision: decision, history: state.contextHistory, followUp: followUp)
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
        try expect(entry["followUp"] as? [String: String] == ["cardID": latest.id, "kind": "continue"],
                   "The routing log is missing the follow-up assessment")
        let expected = [["cardID": latest.id, "action": "remove"], ["cardID": older.id, "action": "pin"]]
        try expect(entry["contextCorrections"] as? [[String: String]] == expected, "The routing log is missing the corrections")
    }

    private static func preview(for request: DraftRequest, suggesting ids: [String]) -> RoutePreview {
        let decision = RouteDecision(topic: request.hint ?? Topic.inbox, cardIDs: ids, lane: .light, model: .haiku, router: "test")
        return RoutePreview(request: request, decision: decision, modelContextIDs: Set(ids), candidateIDs: ids, followUp: nil)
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
