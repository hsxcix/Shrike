import Foundation

/// Builds a small, fresh context per prompt instead of resending a chat history.
/// Stable parts first so prompt caching can apply.
struct ContextBuilder {
    let store: Store

    static let systemAppend = """
    You are running inside Shrike, a chat-free assistant app. There is no chat history:
    each task gets a fresh context with summaries ("task cards") of relevant earlier tasks.
    If a card is not enough, read its full transcript (the jsonl path given) or re-read the
    current files instead of guessing. Work autonomously; there is no one to answer questions
    mid-task, so make sensible assumptions and state them.

    At the very end of your final reply, add a fenced code block with the language tag
    shrike-card containing one JSON object that summarizes this task for future follow-ups:
    {"title": "<max 8 words>", "result": "<one sentence: what is now true>",
     "changed": ["<absolute paths of files created or changed>"],
     "decisions": ["<choices made that later tasks should respect>"],
     "open": ["<unfinished points, known issues, next steps>"]}
    Use empty arrays when nothing applies. Write the card in the language of the prompt.
    """

    func build(prompt: String, topic: String, cards: [TaskCard]) -> String {
        var parts: [String] = ["# Shrike context"]

        let core = store.read("memory/core.md").trimmingCharacters(in: .whitespacesAndNewlines)
        if !core.isEmpty { parts.append("## Core memory\n\(core)") }

        let topicMem = store.topicMemory(topic).trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append("## Topic: \(topic)" + (topicMem.isEmpty ? "" : "\n\(topicMem)"))

        if !cards.isEmpty {
            let rendered = cards.map(render).joined(separator: "\n\n")
            parts.append("## Relevant earlier tasks\n\(rendered)")
        }

        let log = store.recentLogLines(3)
        if !log.isEmpty { parts.append("## Recent activity (all topics)\n" + log.joined(separator: "\n")) }

        parts.append("# Task\n\(prompt)")
        return parts.joined(separator: "\n\n")
    }

    private func render(_ c: TaskCard) -> String {
        var lines = ["### \(c.id) — \(c.title.isEmpty ? String(c.prompt.prefix(80)) : c.title)",
                     "- prompt: \(c.prompt.prefix(400))",
                     "- result: \(c.result.isEmpty ? String(c.answer.prefix(400)) : c.result)"]
        if !c.changed.isEmpty { lines.append("- changed: \(c.changed.joined(separator: ", "))") }
        if !c.decisions.isEmpty { lines.append("- decisions: \(c.decisions.joined(separator: "; "))") }
        if !c.open.isEmpty { lines.append("- open: \(c.open.joined(separator: "; "))") }
        if !c.raw.isEmpty { lines.append("- full transcript: \(c.raw)") }
        return lines.joined(separator: "\n")
    }

    /// Splits the executor's answer into display text and the parsed card fields.
    static func parseCard(from answer: String) -> (text: String, fields: [String: Any]?) {
        guard let start = answer.range(of: "```shrike-card", options: .backwards) else { return (answer, nil) }
        let after = answer[start.upperBound...]
        guard let end = after.range(of: "```") else { return (answer, nil) }
        let json = after[..<end.lowerBound]
        let text = (String(answer[..<start.lowerBound]) + String(after[end.upperBound...]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return (text, fields)
    }
}
