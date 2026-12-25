import Foundation
import Tinfoil

/// Asks an open model that runs in a sealed machine (Tinfoil). The phone first checks the proof of what that
/// machine runs, then locks the request to a key only that machine holds. Our relay (supabase/functions/sealed-ai)
/// adds the API key and the daily limit and passes on bytes it cannot read. If the check fails, nothing is sent.
@MainActor
final class SealedAI {
    static let shared = SealedAI()
    static let model = "glm-5-3"
    static let modelName = "GLM-5.3"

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

    func ask(rules: String, material: String, effort: String) async throws -> String {
        try await send(rules: rules, material: material, effort: effort, token: CloudSync.shared.accessToken())
    }

    func send(rules: String, material: String, effort: String, token: String) async throws -> String {
        do {
            let router = try await connection()
            try await router.ensureVerified()
            checkedAt = Date()
            var r = URLRequest(url: Self.relay.appendingPathComponent("v1/chat/completions"))
            r.httpMethod = "POST"
            r.timeoutInterval = 150
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            r.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": Self.model, "reasoning_effort": effort, "max_tokens": 20_000,
                "messages": [["role": "system", "content": rules], ["role": "user", "content": material]],
            ])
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

    nonisolated static func answer(_ data: Data, status: Int) throws -> String {
        let v = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            switch v?["error"] as? String {
            case "KEY_MISSING": throw Problem(message: "Waiting for the Tinfoil key in Supabase.", waits: true)
            case "LIMIT_REACHED": throw Problem(message: "Today's limit is reached. It goes on tomorrow.", waits: true)
            case "SIGN_IN_REQUIRED": throw Problem(message: "Turn on sync first: the account keeps the daily limit.", waits: true)
            default: throw Problem(message: "The open model did not answer (\(status)). It tries again later.")
            }
        }
        let choice = (v?["choices"] as? [[String: Any]])?.first
        let text = (choice?["message"] as? [String: Any])?["content"] as? String ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem(message: "The open model gave an empty answer.") }
        return text
    }
}
