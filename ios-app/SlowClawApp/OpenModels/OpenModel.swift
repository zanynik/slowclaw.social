import Foundation

/// The one way to an open model. There are two routes, and the Private AI switch in Settings picks one:
/// - hosted, unless the switch is on: an ordinary host through OpenRouter (supabase/functions/open-model). Cheap. Our server, OpenRouter and the
///   host can read the text while they work on it, and only hosts that promise to keep nothing are used.
/// - sealed: a sealed machine at Tinfoil (`SealedAI`). Nobody but that machine can read it. Costs several times more.
/// What the app says about it is here too, so that the words always fit the route. Change web/privacy/index.html with it.
@MainActor
enum OpenModel {
    enum Route { case hosted, sealed }
    /// The Private AI switch. Off until the person turns it on. While it is on nothing may take the hosted route, also not
    /// when the sealed machine fails: then the work waits.
    nonisolated static let privateKey = "slowclaw.open.private"
    nonisolated static var route: Route { UserDefaults.standard.bool(forKey: privateKey) ? .sealed : .hosted }
    nonisolated static let name = "DeepSeek V4.1 Flash"

    /// Before someone turns the Feed on.
    nonisolated static func welcome(_ route: Route) -> String {
        switch route {
        case .hosted: return "To make these, your iPhone sends an entry, with the ideas and earlier entries that belong to it, over our server and a service called OpenRouter to an open AI model at an outside company, such as DeepInfra. Text can be read there while the model works on it. We keep none of it, and we only use companies that promise to keep nothing and not to train on it. Every few hours it also looks through some older ideas and entries in the same way. If your iPhone cannot find a title or the to-dos of an entry itself, the model does that in the same way. If you want nobody to be able to read it, turn on Private AI in Settings first."
        case .sealed: return "To make these, your iPhone locks an entry with the ideas and earlier entries that belong to it, and sends them to an open AI model in a sealed machine. The iPhone checks that machine first. Neither SlowClaw nor the company that runs the machine can read them, and they are not kept. Every few hours it also looks through some older ideas and entries in the same way. If your iPhone cannot find a title or the to-dos of an entry itself, the model does that in the same way."
        }
    }

    /// In Settings, after what is sent.
    nonisolated static func handling(_ route: Route) -> String {
        switch route {
        case .hosted: return "over SlowClaw's server to \(name), through OpenRouter. Our server stores none of the text, only your account, the time, the size and the cost. The text can be read while the model works on it. Only hosts that promise to keep nothing and not to train on it are used."
        case .sealed: return "to \(name) in a sealed machine at Tinfoil, which the iPhone checks first. SlowClaw's server passes it on and cannot read it; it sees your account, the time, the size and the cost."
        }
    }

    struct Problem: LocalizedError {
        let message: String
        /// Trying again soon will not help: no access, no key, or today's limit is reached.
        var waits = false
        var errorDescription: String? { message }
    }

    struct Reply: Equatable {
        var text: String
        /// What a search of the web sent out, word for word, and the pages it returned.
        var queries: [String] = []
        var sources: [Source] = []
    }

    struct Source: Equatable { var url: String; var published: String? }

    static func ask(rules: String, material: String, effort: String) async throws -> String {
        try await send(rules: rules, material: material, effort: effort, web: false).text
    }

    /// Lets the model search the web. A search company sees the queries, so `subjects` must be general and never hold
    /// anything from a journal: only `OpenDiscover` calls this.
    static func search(rules: String, subjects: String) async throws -> Reply {
        try await send(rules: rules, material: subjects, effort: "low", web: true)
    }

    private static func send(rules: String, material: String, effort: String, web: Bool) async throws -> Reply {
        let token = try await CloudSync.shared.accessToken()
        switch route {
        case .hosted: return try await hosted(rules: rules, material: material, effort: effort, token: token, web: web)
        case .sealed: return try await SealedAI.shared.send(rules: rules, material: material, effort: effort, token: token, web: web)
        }
    }

    static func hosted(rules: String, material: String, effort: String, token: String, web: Bool = false) async throws -> Reply {
        var r = URLRequest(url: URL(string: CloudSync.projectURL + "/functions/v1/open-model/" + (web ? "search" : "ask"))!)
        r.httpMethod = "POST"
        r.timeoutInterval = 150
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["rules": rules, "material": material, "effort": effort])
        let answered: (Data, URLResponse)
        do { answered = try await URLSession.shared.data(for: r) }
        catch { throw Problem(message: "Could not reach the open model. It tries again later.") }
        return try answer(answered.0, status: (answered.1 as? HTTPURLResponse)?.statusCode ?? 0)
    }

    nonisolated static func answer(_ data: Data, status: Int) throws -> Reply {
        let v = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            switch v?["error"] as? String {
            case "KEY_MISSING": throw Problem(message: "Waiting for the AI key in Supabase.", waits: true)
            case "KEY_REFUSED": throw Problem(message: "OpenRouter does not accept the key in Supabase.", waits: true)
            case "OUT_OF_CREDIT": throw Problem(message: "The OpenRouter account has no credit left.", waits: true)
            case "LIMIT_REACHED": throw Problem(message: "The limit is reached for now. It goes on another day.", waits: true)
            case "TOTAL_REACHED": throw Problem(message: "The Feed is resting: SlowClaw has used up what it can spend on AI for now. It goes on by itself, at the latest next month. Your journal works as always.", waits: true)
            case "SIGN_IN_REQUIRED", "NO_ACCESS": throw Problem(message: "Set up your Feed in Settings first.", waits: true)
            default: throw Problem(message: "The open model did not answer (\(status)). It tries again later.")
            }
        }
        // Our own server's answer, with what a search sent out and found.
        if let text = v?["text"] as? String {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem(message: "The open model gave an empty answer.") }
            let sources = (v?["sources"] as? [[String: Any]] ?? []).compactMap { s in (s["url"] as? String).map { Source(url: $0, published: nil) } }
            return Reply(text: text, queries: v?["queries"] as? [String] ?? [], sources: sources)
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
