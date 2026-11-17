import Foundation
import NaturalLanguage

/// Builds a small, fresh context per prompt instead of resending a chat history.
/// Stable parts first so prompt caching can apply.
struct ContextBuilder {
    let store: Store

    static let escalateMarker = "[[SHRIKE_ESCALATE]]"
    static let strongerMarker = "[[SHRIKE_STRONGER]]"

    /// Added for Haiku/Sonnet when Apple Intelligence picked the model (not the user):
    /// lets the model hand a task it can't do well to the next stronger one, before working on it.
    static let strongerNote = """


    Model choice: Shrike picked a cheaper model for this task. If, before starting, you judge
    that this task clearly needs a stronger model to be done well (hard reasoning, tricky
    debugging, architecture, high-stakes writing), reply with exactly \(strongerMarker) and
    nothing else, without using any tools. Shrike then reruns it on a stronger model.
    Otherwise just do the task; do not escalate for ordinary tasks.
    """

    /// Full lane: appended to Claude Code's own system prompt.
    static let fullSystemAppend = """
    You are running inside Shrike, a chat-free assistant app. There is no chat history:
    each task gets a fresh context with summaries ("task cards") of relevant earlier tasks.
    If a card is not enough, read its full transcript (the jsonl path given) or re-read the
    current files instead of guessing. Work autonomously; there is no one to answer questions
    mid-task, so make sensible assumptions and state them.

    """ + cardInstruction

    /// Light lane: replaces Claude Code's system prompt entirely. No tools.
    static var lightSystemPrompt: String {
        var s = """
        You are Shrike, a personal assistant. Answer directly and concisely, using your own knowledge and the context provided (task cards of earlier
        tasks). There is no chat history beyond that context, and no one answers questions
        mid-task, so make sensible assumptions and state them briefly.

        You have no tools in this mode: you cannot read or change files, run commands, open apps
        or browse the web. If a proper answer needs any of that, or needs current information
        (today's news, prices, weather, anything after your training data), reply with exactly
        \(escalateMarker) and nothing else. Shrike then reruns the task with full tools.
        Do not escalate for things you can answer well from knowledge.

        Language: always reply (and write the card) in the language of the prompt under
        "# Task", even if the notes, context or earlier cards are in another language.

        """ + cardInstruction
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let about = try? String(contentsOf: home.appendingPathComponent(".claude/CLAUDE.md"), encoding: .utf8) {
            s += """


            # About the user (their notes for assistants)
            You cannot edit files here, so ignore any instructions in these notes about updating
            memory files, and never claim to have saved anything.

            \(about)
            """
        }
        return s
    }

    static let cardInstruction = """
    At the very end of your final reply, add a fenced code block with the language tag
    shrike-card containing one JSON object that summarizes this task for future follow-ups:
    {"title": "<max 8 words>", "result": "<one sentence: what is now true>",
     "changed": ["<absolute paths of files created or changed>"],
     "decisions": ["<choices made that later tasks should respect>"],
     "open": ["<unfinished points, known issues, next steps>"]}
    Use empty arrays when nothing applies. Write the card in the language of the prompt under "# Task".
    """

    func build(prompt: String, topic: String, cards: [TaskCard], excluding removedIDs: Set<String>,
               followUp: FollowUpAssessment?) -> String {
        var parts: [String] = ["# Shrike context"]

        let core = store.read("memory/core.md").trimmingCharacters(in: .whitespacesAndNewlines)
        if !core.isEmpty { parts.append("## Core memory\n\(core)") }

        let topicMem = store.topicMemory(topic).trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append("## Topic: \(topic)" + (topicMem.isEmpty ? "" : "\n\(topicMem)"))

        if !cards.isEmpty {
            let answerID: String?
            switch followUp?.kind {
            case .edit, .unclassified: answerID = followUp?.cardID
            case .repeatTask, .continueTopic: answerID = nil
            case .independent, nil: answerID = cards.max { $0.createdAt < $1.createdAt }?.id
            }
            let rendered = cards.sorted { $0.createdAt < $1.createdAt }
                .map { render($0, withAnswer: $0.id == answerID, fullAnswer: followUp?.kind == .edit) }
                .joined(separator: "\n\n")
            parts.append("## Relevant earlier tasks\n\(rendered)")
        }

        let log = store.recentLogLines(3, excluding: removedIDs)
        if !log.isEmpty { parts.append("## Recent activity (all topics)\n" + log.joined(separator: "\n")) }

        parts.append("# Task\n\(prompt)")
        // Short follow-ups ("make it shorter") are about a text whose language should win.
        if prompt.split(separator: " ").count >= 5, let lang = Self.languageName(of: prompt) {
            parts.append("(Reply and write the card in \(lang), the language of this task.)")
        }
        return parts.joined(separator: "\n\n")
    }

    /// On-device language detection, so notes in another language don't pull the reply language.
    static func languageName(of text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let lang = r.dominantLanguage, lang != .undetermined,
              let conf = r.languageHypotheses(withMaximum: 1)[lang], conf > 0.6 else { return nil }
        return Locale(identifier: "en").localizedString(forLanguageCode: lang.rawValue)
    }

    private func render(_ c: TaskCard, withAnswer: Bool, fullAnswer: Bool) -> String {
        var lines = ["### \(c.id) — \(c.title.isEmpty ? String(c.prompt.prefix(80)) : c.title)",
                     "- prompt: \(c.prompt.prefix(400))",
                     "- result: \(c.result.isEmpty ? String(c.answer.prefix(400)) : c.result)"]
        if !c.changed.isEmpty { lines.append("- changed: \(c.changed.joined(separator: ", "))") }
        if !c.decisions.isEmpty { lines.append("- decisions: \(c.decisions.joined(separator: "; "))") }
        if !c.open.isEmpty { lines.append("- open: \(c.open.joined(separator: "; "))") }
        if withAnswer, !c.answer.isEmpty {
            let limit = 4000   // ~1k tokens
            let answer = !fullAnswer && c.answer.count > limit
                ? String(c.answer.prefix(limit)) + "\n[… truncated, see transcript]" : c.answer
            lines.append("- previous answer (verbatim):\n\n\(answer)\n")
        }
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
