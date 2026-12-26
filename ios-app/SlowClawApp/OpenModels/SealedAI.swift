import Foundation
import Tinfoil

/// Asks an open model that runs in a sealed machine (Tinfoil). The phone first checks the proof of what that
/// machine runs, then locks the request to a key only that machine holds. Our relay (supabase/functions/sealed-ai)
/// adds the API key and the daily limit and passes on bytes it cannot read. If the check fails, nothing is sent.
@MainActor
final class SealedAI {
    static let shared = SealedAI()
    /// Words, searches and pictures. The relay also allows "glm-5-3", which wrote the pieces until 0.19.
    static let model = "deepseek-v4-1-flash"
    static let modelName = "DeepSeek V4.1 Flash"

    struct Problem: LocalizedError {
        let message: String
        /// Trying again soon will not help: no access, no key, or today's limit is reached.
        var waits = false
        var errorDescription: String? { message }
    }

    private static let relay = URL(string: CloudSync.projectURL + "/functions/v1/sealed-ai")!
    private var router: RouterHTTPClient?
    /// When a sealed machine last passed the check.
    private(set) var checkedAt: Date?

    private func connection() async throws -> RouterHTTPClient {
        if let router { return router }
        let r = try await RouterHTTPClient(options: .init(
            transport: .ehbp(proxyURL: Self.relay),
            fetchAttestation: .relay(Self.relay),
            fetchRouterAttestation: .relay(Self.relay)
        ))
        router = r
        return r
    }

    struct Reply: Equatable {
        var text: String
        /// What a search of the web sent out, word for word, and the pages it returned.
        var queries: [String] = []
        var sources: [Source] = []
    }

    struct Source: Equatable { var url: String; var published: String? }

    func ask(rules: String, material: String, effort: String, model: String = SealedAI.model) async throws -> String {
        try await send(rules: rules, material: material, effort: effort, token: CloudSync.shared.accessToken(), model: model).text
    }

    /// Lets the sealed machine search the web. Its search company sees the queries, so `subjects` must be general and
    /// never hold anything from a journal: only `OpenDiscover` calls this.
    func search(rules: String, subjects: String) async throws -> Reply {
        try await send(rules: rules, material: subjects, effort: "low", token: CloudSync.shared.accessToken(), web: true)
    }

    func send(rules: String, material: String, effort: String, token: String, web: Bool = false, model: String = SealedAI.model) async throws -> Reply {
        do {
            let router = try await connection()
            try await router.ensureVerified()
            checkedAt = Date()
            var r = URLRequest(url: Self.relay.appendingPathComponent(web ? "v1/responses" : "v1/chat/completions"))
            r.httpMethod = "POST"
            r.timeoutInterval = 150
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            // The machine compares this with the locked request, so the relay can keep to its list without reading it.
            r.setValue(model, forHTTPHeaderField: "X-SlowClaw-Model")
            let body: [String: Any] = web ? [
                "model": model, "chat_template_kwargs": ["reasoning_effort": effort], "max_output_tokens": 20_000,
                "instructions": rules, "input": material, "tools": [["type": "web_search"]], "include": ["web_search_call.action.sources"],
            ] : [
                "model": model, "reasoning_effort": effort, "max_tokens": 20_000,
                "messages": [["role": "system", "content": rules], ["role": "user", "content": material]],
            ]
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await router.data(for: r)
            return try Self.answer(data, status: response.statusCode)
        } catch let error as TinfoilError {
            // Look for a machine again next time.
            router = nil
            if case .attestationError = error {
                throw Problem(message: "The sealed machine did not pass the check, so no journal text was sent.")
            }
            throw Problem(message: "Could not reach the open model. It tries again later.")
        }
    }

    nonisolated static func answer(_ data: Data, status: Int) throws -> Reply {
        let v = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            switch v?["error"] as? String {
            case "KEY_MISSING": throw Problem(message: "Waiting for the Tinfoil key in Supabase.", waits: true)
            case "LIMIT_REACHED": throw Problem(message: "The limit is reached for now. It goes on another day.", waits: true)
            case "SIGN_IN_REQUIRED": throw Problem(message: "Set up your Feed in Settings first.", waits: true)
            default: throw Problem(message: "The open model did not answer (\(status)). It tries again later.")
            }
        }
        if let output = v?["output"] as? [[String: Any]] { return try searched(output) }
        let choice = (v?["choices"] as? [[String: Any]])?.first
        let text = (choice?["message"] as? [String: Any])?["content"] as? String ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem(message: "The open model gave an empty answer.") }
        return Reply(text: text)
    }

    /// The answer of a request that could search: its searches with their pages, then the text.
    nonisolated private static func searched(_ output: [[String: Any]]) throws -> Reply {
        var reply = Reply(text: "")
        for item in output {
            if item["type"] as? String == "web_search_call", let action = item["action"] as? [String: Any] {
                if let q = action["query"] as? String, !q.isEmpty { reply.queries.append(q) }
                // Sometimes it opens a page it found; that has an address and no query.
                if action["type"] as? String == "open_page", let url = action["url"] as? String { reply.sources.append(Source(url: url, published: nil)) }
                for s in action["sources"] as? [[String: Any]] ?? [] {
                    if let url = s["url"] as? String { reply.sources.append(Source(url: url, published: s["published_date"] as? String)) }
                }
            } else if item["type"] as? String == "message" {
                for c in item["content"] as? [[String: Any]] ?? [] { reply.text += c["text"] as? String ?? "" }
            }
        }
        guard !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem(message: "The open model gave an empty answer.") }
        return reply
    }
}
