import Foundation

/// What the router learns from one earlier card, fully automatic: the decision that, judging by
/// what actually happened, would have been right, and how much to trust that.
///
/// Weights: 3 = the user's own choice (@model), 2 = learned from the outcome (escalation,
/// rephrased right after, or the task turned out simpler than the model picked),
/// 1 = the router's own unchecked pick. Weighted examples keep the router from reinforcing
/// its own mistakes (e.g. Opus for a file summary) while still learning from everything.
struct Lesson {
    var tier: ModelTier
    var lane: Lane
    var weight: Double
    var why: String      // short reason, for --learned and debugging

    /// `history` = all cards in time order (used to spot a rephrased follow-up).
    static func from(_ card: TaskCard, history: [TaskCard]) -> Lesson? {
        guard card.status == .done, let picked = ModelTier(rawValue: card.tier),
              card.tierSource != "env", card.tierSource != "menu" else { return nil }
        let tools = card.steps.filter { !$0.hasPrefix("Needs ") }.count
        let escalatedLane = card.lane.contains("→")
        var lane: Lane = card.lane.hasSuffix("full") ? .full : .light

        // The user's own pick: trust it as is.
        if card.tierSource.hasPrefix("@override") {
            return Lesson(tier: picked, lane: lane, weight: 3, why: "user picked")
        }

        var tier = picked
        var weight = 1.0
        var why = "router pick"

        // The model asked for a stronger one: the final tier is the right one.
        if card.tierSource.hasSuffix("+up") { weight = 2; why = "escalated model" }
        // Light had to escalate: full lane was right.
        if escalatedLane { weight = 2; why = why == "router pick" ? "escalated lane" : why + ", lane" }

        // Asked again in other words right after: the answer was weak, so one tier up.
        if let next = history.first(where: { $0.createdAt > card.createdAt }),
           next.createdAt.timeIntervalSince(card.createdAt) < 10 * 60, next.topic == card.topic,
           similarity(card.prompt, next.prompt) >= 0.5, tier < .opus {
            tier = ModelTier.allCases[ModelTier.allCases.firstIndex(of: tier)! + 1]
            return Lesson(tier: tier, lane: lane, weight: 2, why: "rephrased right after")
        }

        // Simpler than picked: few tools, no files changed, short prompt and answer.
        // Prompt length guards important writing (letters, applications come with detail).
        if !card.tierSource.hasSuffix("+up") && card.changed.isEmpty {
            let promptWords = card.prompt.split(whereSeparator: \.isWhitespace).count
            let answer = card.answer.count
            var cap = tier
            if tools <= 2 && answer < 3000 && promptWords <= 12 { cap = .haiku }
            else if tools <= 6 && answer < 6000 && promptWords <= 25 { cap = .sonnet }
            if cap < tier { tier = cap; weight = 2; why = "simpler than \(picked.rawValue)" }
            // Full lane without a single tool call: the light lane (~5k instead of ~37k tokens) was enough.
            if lane == .full && !escalatedLane && tools == 0 {
                lane = .light; weight = 2; why += why.hasPrefix("simpler") ? ", no tools" : "; no tools used"
            }
        }
        return Lesson(tier: tier, lane: lane, weight: weight, why: why)
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let x = AppleRouter.words(a), y = AppleRouter.words(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    /// `Shrike --learned [data dir]`: what the router learns from each card (read-only, free).
    static func printAll(root: URL?) {
        let cards = Store(root: root ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Shrike"))
            .loadCards().sorted { $0.createdAt < $1.createdAt }
        for c in cards {
            guard let l = from(c, history: cards) else { continue }
            let picked = "\(c.tier)/\(c.lane.hasSuffix("full") ? "full" : "light")"
            print("\(picked)\t→ \(l.tier.rawValue)/\(l.lane.rawValue)\tw=\(Int(l.weight))\t\(l.why)\t\(c.prompt.prefix(60))")
        }
    }
}
