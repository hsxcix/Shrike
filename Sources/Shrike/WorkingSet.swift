import SwiftUI

struct DraftRequest: Equatable {
    let prompt: String
    let forcedModel: ModelTier?
    let hint: String?
    let previousCardID: String?

    init(text: String, selectedTopic: String?, previousCardID: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = text.hasPrefix("@") ? text.dropFirst().prefix(while: \.isLetter) : ""
        forcedModel = ModelTier(rawValue: prefix.lowercased())
        prompt = forcedModel == nil ? text : String(text.dropFirst(prefix.count + 1))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        hint = selectedTopic == Topic.all ? nil : selectedTopic
        self.previousCardID = previousCardID
    }
}

struct RoutePreview {
    let request: DraftRequest
    let decision: RouteDecision
    let modelContextIDs: Set<String>
    let candidateIDs: [String]
    let followUp: FollowUpAssessment?
}

struct ContextCorrection: Equatable {
    enum Action: String { case pin, remove }

    let cardID: String
    let action: Action
}

struct WorkingSet {
    let cards: [TaskCard]
    let corrections: [ContextCorrection]
    private let overrides: [String: ContextCorrection.Action]

    init(suggestedIDs: [String], corrections: [ContextCorrection], history: [TaskCard]) {
        self.corrections = corrections
        let overrides = Dictionary(corrections.map { ($0.cardID, $0.action) }, uniquingKeysWith: { _, last in last })
        self.overrides = overrides
        let suggestions = Set(suggestedIDs)
        cards = history.filter { card in
            if let action = overrides[card.id] { return action == .pin }
            return suggestions.contains(card.id)
        }
    }

    func isPinned(_ id: String) -> Bool { overrides[id] == .pin }

    var removedIDs: Set<String> {
        Set(overrides.compactMap { $0.value == .remove ? $0.key : nil })
    }
}

@MainActor
final class TaskDraft: ObservableObject {
    @Published var text = ""
    @Published private var routePreview: RoutePreview?
    @Published private(set) var corrections: [ContextCorrection] = []

    private var pendingRequest: DraftRequest?
    private var routing: Task<Void, Never>?
    private var isDebouncing = false

    deinit { routing?.cancel() }

    func preview(for request: DraftRequest) -> RoutePreview? {
        routePreview?.request == request ? routePreview : nil
    }

    func refresh(_ request: DraftRequest, immediately: Bool = false,
                 prepare: @escaping (DraftRequest) async -> RoutePreview) {
        if preview(for: request) != nil { return }
        if pendingRequest == request, !immediately || !isDebouncing { return }

        routing?.cancel()
        routePreview = nil
        guard !request.prompt.isEmpty else {
            pendingRequest = nil
            routing = nil
            return
        }

        pendingRequest = request
        isDebouncing = !immediately
        routing = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            self?.isDebouncing = false
            let preview = await prepare(request)
            guard !Task.isCancelled, let self else { return }
            self.pendingRequest = nil
            self.routing = nil
            self.routePreview = preview
        }
    }

    func pin(_ id: String) {
        guard corrections.last(where: { $0.cardID == id })?.action != .pin else { return }
        corrections.append(ContextCorrection(cardID: id, action: .pin))
    }

    func remove(_ id: String) {
        corrections.append(ContextCorrection(cardID: id, action: .remove))
    }

    func reset() {
        routing?.cancel()
        routing = nil
        pendingRequest = nil
        routePreview = nil
        corrections = []
        text = ""
    }
}
