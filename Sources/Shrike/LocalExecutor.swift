import Foundation
import FoundationModels

/// Answers entirely on-device with Apple Intelligence: free, private, offline, no tools.
/// The on-device model has ~4k tokens of context, so the context is trimmed.
final class AppleLocalExecutor: Executor {
    private var task: Task<Void, Never>?

    func run(_ request: ExecutorRequest, onEvent: @escaping (ExecutorEvent) -> Void) async throws {
        onEvent(.started(sessionID: "", model: "apple-on-device"))
        let instructions = """
        You are Shrike, a personal assistant running fully on-device. Answer directly and
        concisely. For follow-ups like "make it shorter", edit the previous answer and keep its
        language. Only if the task really needs files, apps or the internet, say in one short
        sentence that you cannot access them; otherwise never mention your limits.
        """
        // Keep well inside the ~4k token window: the task itself always survives.
        var prompt = request.prompt
        if prompt.count > 9000 {
            let task = prompt.range(of: "# Task").map { String(prompt[$0.lowerBound...]) } ?? String(prompt.suffix(3000))
            prompt = String(prompt.prefix(max(0, 9000 - task.count))) + "\n[… context trimmed]\n\n" + task
        }
        let user = NSFullUserName().isEmpty ? NSUserName() : NSFullUserName()
        prompt = "Facts: the user's name is \(user). Your name is Shrike.\n\n" + prompt
        do {
            let session = LanguageModelSession(instructions: instructions)
            let answer = try await session.respond(to: prompt).content

            // Card fields with guided generation (second small on-device call)
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Card", properties: [
                .init(name: "title", description: "max 8 words, language of the task", schema: .init(type: String.self)),
                .init(name: "result", description: "one sentence: what was answered", schema: .init(type: String.self)),
            ]), dependencies: [])
            var card = ""
            if let c = try? await LanguageModelSession().respond(
                to: "Task: \(prompt.suffix(1500))\n\nAnswer: \(answer.prefix(1500))", schema: schema).content {
                let fields: [String: Any] = ["title": (try? c.value(String.self, forProperty: "title")) ?? "",
                                             "result": (try? c.value(String.self, forProperty: "result")) ?? ""]
                if let data = try? JSONSerialization.data(withJSONObject: fields),
                   let json = String(data: data, encoding: .utf8) {
                    card = "\n\n```shrike-card\n\(json)\n```"
                }
            }
            onEvent(.finished(answer: answer + card, isError: false, costUSD: 0, tokens: 0))
        } catch {
            onEvent(.finished(answer: "Apple Intelligence could not answer: \(error.localizedDescription)",
                              isError: true, costUSD: 0, tokens: 0))
        }
    }

    func cancel() {}
}
