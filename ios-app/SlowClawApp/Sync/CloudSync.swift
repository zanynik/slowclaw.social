import Foundation
import CryptoKit
import Security

/// Text-only sync with Supabase (journals, to-dos, ideas, reactions). Audio never
/// leaves the phone. Last edit wins per record; the server rejects older writes.
/// An account can also be phone-only: then nothing syncs, and it only opens the open model and the commons.
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()

    // Public client configuration (safe to ship; access is enforced by row-level security).
    static let projectURL = "https://docmtelcjyvfyjlujibb.supabase.co"
    static let publishableKey = "sb_publishable_w9ZdQLfwKjo56BDs24ziag_tt2_X_Z3"

    struct Session: Codable {
        var access: String
        var refresh: String
        var expires: Double
        var userID: String
        var email: String
        /// Set for an account whose journals stay on the phone. It is kept with the session, in the Keychain, because the
        /// session outlives the app's settings when the app is deleted and installed again.
        var phoneOnly: Bool? = nil
    }

    @Published private(set) var session: Session?
    @Published private(set) var syncing = false
    @Published private(set) var lastSynced: Date?
    @Published var status: String?

    private let store = Store.shared
    private var pushTask: Task<Void, Never>?
    private let http: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private static let keychain: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.slowclaw.supabase",
        kSecAttrAccount as String: "session",
    ]

    init() {
        var q = Self.keychain
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data {
            session = try? JSONDecoder().decode(Session.self, from: data)
        }
        if let t = UserDefaults.standard.object(forKey: "slowclaw.sync.last") as? Double {
            lastSynced = Date(timeIntervalSince1970: t)
        }
        store.onLocalChange = { [weak self] in self?.schedulePush() }
    }

    var signedIn: Bool { session != nil }
    /// Journals go to the cloud only when this is true.
    var syncs: Bool { session != nil && session?.phoneOnly != true }
    var phoneOnly: Bool { session?.phoneOnly == true }

    /// Accounts created from the phone's Nostr key have a placeholder email.
    var accountLabel: String {
        guard let s = session else { return "" }
        return s.email.hasSuffix("@phone.slowclaw.invalid") ? "This iPhone's key" : s.email
    }

    // MARK: - Auth

    struct CloudError: LocalizedError {
        let message: String
        /// True when the auth server answered 400/401/403 (as opposed to a network failure).
        var rejected = false
        /// The server's own word for it.
        var code: String? = nil
        /// The code of words that were read and may not be published.
        static let refused = "REFUSED"
        var errorDescription: String? { message }
    }

    func signIn(email: String, password: String) async throws {
        let v = try await authRequest(path: "/auth/v1/token?grant_type=password",
                                      body: ["email": email, "password": password])
        try adopt(v, fallbackEmail: email)
        // A new sign-in pushes everything once so the cloud has a full copy.
        store.markAllDirty()
        AtlasStore.shared.markAllDirty()
        WorksStore.shared.markAllDirty()
        DiscoverStore.shared.markAllDirty()
        resetCursors()
        await linkIdentity()
        await sync()
    }

    // MARK: - Nostr key sign-in

    private var functionsURL: String { Self.projectURL + "/functions/v1/" }

    /// Calls an edge function. `nostr` signs the exact body with the phone's key (NIP-98).
    private func function(_ name: String, _ value: [String: Any], nostr: Bool = false, bearer: String? = nil, timeout: TimeInterval = 30) async throws -> [String: Any] {
        let url = functionsURL + name
        let body = try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.timeoutInterval = timeout
        r.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if nostr {
            r.setValue(try NostrIdentity.httpAuthorization(url: url, body: body), forHTTPHeaderField: "Authorization")
        } else if let bearer {
            r.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        }
        r.httpBody = body
        let (data, response) = try await http.data(for: r)
        let v = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let error = v["error"] as? String {
            let known: [String: String] = [
                "QR_EXPIRED": "That code has expired. Refresh the page for a new one.",
                "PHONE_PROOF_INVALID": "This iPhone's clock looks wrong. Check Date & Time in Settings.",
                "SIGN_IN_REQUIRED": "Please sign in again.",
            ]
            throw CloudError(message: known[error] ?? "The server said: \(error)", rejected: true, code: error)
        }
        guard (200..<300).contains(code) else { throw CloudError(message: "Request failed (\(code)).") }
        return v
    }

    /// Signs in with the phone's Nostr key: no email or password. The first time this
    /// creates an account that belongs to the key.
    func signInWithKey() async throws {
        let v = try await function("cloud-login", ["action": "login", "nonce": Hex.random(32)], nostr: true)
        try adopt(v, fallbackEmail: "")
        UserDefaults.standard.set(session?.userID, forKey: linkedKey)
        store.markAllDirty()
        AtlasStore.shared.markAllDirty()
        WorksStore.shared.markAllDirty()
        DiscoverStore.shared.markAllDirty()
        resetCursors()
        await sync()
    }

    /// Signs in with the phone's key and keeps everything here: nothing is marked for upload, and `sync` sends nothing.
    func signInPrivately() async throws {
        let v = try await function("cloud-login", ["action": "login", "nonce": Hex.random(32)], nostr: true)
        try adopt(v, fallbackEmail: "", phoneOnly: true)
    }

    /// Opens the open model for this account. Nobody needs a code; one can give higher limits.
    func join(code: String) async throws {
        do {
            guard try await value("sealed_ai_join", ["p_code": code]) as? Bool == true else {
                throw CloudError(message: code.isEmpty ? "New Feeds are closed right now. Your journal works as always." : "That code does not work. Check it, or leave it empty.")
            }
        } catch let error as CloudError where error.message == "TOO_MANY_TODAY" {
            throw CloudError(message: "Too many new Feeds were started today. Try again tomorrow. Your journal works as always.")
        }
    }

    /// Has the exact words read before they become public. Each group is what belongs together: the public name alone, or
    /// a piece's title, text, picture, description and subjects, or a book's title, description and cover. The server refuses to publish words that have not passed.
    func check(_ groups: [[String]], book: Bool = false) async throws {
        let s = try await validSession()
        let v: [String: Any]
        do { v = try await function("commons-check", ["texts": groups], bearer: s.access, timeout: 150) }
        catch let error as CloudError { throw CloudError(message: PublishPrompt.explain(error.code ?? error.message), code: error.code) }
        if v["ok"] as? Bool != true { throw CloudError(message: PublishPrompt.refused(v["reason"] as? String ?? "", book: book), code: CloudError.refused) }
    }

    /// Deletes the account and everything the server holds for it. What is on this iPhone stays.
    func deleteAccount() async throws {
        let s = try await validSession()
        _ = try await function("account-delete", ["confirm": "DELETE"], bearer: s.access)
        OpenWriter.shared.enabled = false
        WorksStore.shared.accountDeleted()
        signOut()
    }

    private var linkedKey: String { "slowclaw.nostr.linked-account" }

    /// Ties the phone's key to the signed-in account so browsers can be signed in by QR.
    /// Needs both a fresh signature from the key and this account's session.
    func linkIdentity() async {
        guard let s = try? await validSession(), UserDefaults.standard.string(forKey: linkedKey) != s.userID else { return }
        do {
            _ = try await function("cloud-login", ["action": "link", "access_token": s.access], nostr: true)
            UserDefaults.standard.set(s.userID, forKey: linkedKey)
        } catch {
            status = "Could not link this iPhone's key: \(error.localizedDescription)"
        }
    }

    /// Hands a browser its own session: the server issues one for this account after
    /// checking the key's signature, and the phone seals it with the key from the QR code
    /// so the relay only ever sees ciphertext.
    func approveBrowser(id: String, key: String) async throws {
        guard syncs else { throw CloudError(message: "Turn on sync first (Settings → Sync), then scan again.") }
        UserDefaults.standard.removeObject(forKey: linkedKey)
        await linkIdentity()
        let current = try await validSession()
        let v = try await function("cloud-login", ["action": "login", "nonce": id], nostr: true)
        guard let access = v["access_token"] as? String, let refresh = v["refresh_token"] as? String,
              let user = v["user"] as? [String: Any], user["id"] as? String == current.userID else {
            throw CloudError(message: "This iPhone's key belongs to a different account. Sign out and back in, then try again.")
        }
        let payload: [String: Any] = ["nonce": id, "access_token": access, "refresh_token": refresh,
                                      "expires_in": v["expires_in"] ?? 3600,
                                      "email": current.email, "expires_at": Date().timeIntervalSince1970 + 120]
        guard let keyBytes = Hex.bytes(key), keyBytes.count == 32 else { throw CloudError(message: "Invalid code.") }
        let sealed = try AES.GCM.seal(try JSONSerialization.data(withJSONObject: payload),
                                      using: SymmetricKey(data: keyBytes),
                                      authenticating: Data(("cloud-qr/" + id).utf8))
        guard let combined = sealed.combined else { throw CloudError(message: "Could not seal the session.") }
        _ = try await function("cloud-qr", ["action": "complete", "id": id, "payload": combined.base64EncodedString()],
                               bearer: current.access)
    }

    func sendPasswordReset(email: String) async throws {
        // The link in the email opens the website, which lets the owner choose a new password.
        _ = try await authRequest(path: "/auth/v1/recover?redirect_to=https%3A%2F%2Fslowclaw.social%2F", body: ["email": email])
    }

    func signOut() {
        session = nil
        UserDefaults.standard.removeObject(forKey: linkedKey)
        SecItemDelete(Self.keychain as CFDictionary)
        resetCursors()
        WorksStore.shared.authorID = nil
        PublishQueue.shared.clear()
        status = nil
    }

    private func adopt(_ v: [String: Any], fallbackEmail: String, phoneOnly: Bool = false) throws {
        guard let access = v["access_token"] as? String, let refresh = v["refresh_token"] as? String else {
            throw CloudError(message: "Sign-in did not return a session.")
        }
        let user = v["user"] as? [String: Any]
        guard let id = user?["id"] as? String else { throw CloudError(message: "Sign-in returned no account.") }
        let expiresIn = (v["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        let s = Session(access: access, refresh: refresh, expires: Date().timeIntervalSince1970 + expiresIn,
                        userID: id, email: (user?["email"] as? String) ?? fallbackEmail, phoneOnly: phoneOnly ? true : nil)
        if let old = session, old.userID != s.userID { resetCursors() }
        try saveSession(s)
    }

    private func saveSession(_ s: Session) throws {
        let data = try JSONEncoder().encode(s)
        SecItemDelete(Self.keychain as CFDictionary)
        var q = Self.keychain
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else {
            throw CloudError(message: "Could not save the sign-in securely.")
        }
        session = s
    }

    /// For the functions that reach the open model, which check who is asking.
    func accessToken() async throws -> String { try await validSession().access }

    /// One refresh at a time: a refresh token works once, and using it twice would sign the phone out.
    private var refreshing: Task<Session, Error>?

    private func validSession() async throws -> Session {
        guard let s = session else { throw CloudError(message: "Not signed in.") }
        guard s.expires < Date().timeIntervalSince1970 + 120 else { return s }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refreshed(s) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refreshed(_ old: Session) async throws -> Session {
        var s = old
        let v: [String: Any]
        do {
            v = try await authRequest(path: "/auth/v1/token?grant_type=refresh_token", body: ["refresh_token": s.refresh])
        } catch let error as CloudError where error.rejected {
            // A phone-only account has no password to ask for: its key signs in again.
            if old.phoneOnly == true {
                try await signInPrivately()
                if let session { return session }
            }
            // The refresh token was revoked or already used: the session cannot recover.
            signOut()
            throw CloudError(message: "Signed out. Please sign in again to keep syncing.")
        }
        guard let access = v["access_token"] as? String, let refresh = v["refresh_token"] as? String else {
            throw CloudError(message: "Please sign in again.")
        }
        s.access = access
        s.refresh = refresh
        s.expires = Date().timeIntervalSince1970 + ((v["expires_in"] as? Double) ?? 3600)
        try saveSession(s)
        return s
    }

    private func authRequest(path: String, body: [String: Any]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: Self.projectURL + path)!)
        r.httpMethod = "POST"
        r.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await http.data(for: r)
        let v = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else {
            let known: [String: String] = [
                "invalid_credentials": "Email or password is incorrect.",
                "email_not_confirmed": "Confirm your email first (check your inbox), then sign in.",
                "user_already_exists": "An account with this email already exists. Sign in instead.",
                "weak_password": "Choose a longer password (at least 10 characters).",
                "over_email_send_rate_limit": "Too many emails were sent. Try again in an hour.",
                "over_request_rate_limit": "Too many attempts. Wait a few minutes.",
            ]
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let rejected = [400, 401, 403].contains(status)
            if let c = v["error_code"] as? String, let m = known[c] { throw CloudError(message: m, rejected: rejected) }
            let msg = (v["msg"] as? String) ?? (v["error_description"] as? String) ?? (v["message"] as? String)
            throw CloudError(message: msg ?? "Request failed (\(status)).", rejected: rejected)
        }
        return v
    }

    // MARK: - REST

    private func rest(_ method: String, _ pathAndQuery: String, body: Data? = nil, prefer: String? = nil) async throws -> Data {
        let s = try await validSession()
        var r = URLRequest(url: URL(string: Self.projectURL + "/rest/v1/" + pathAndQuery)!)
        r.httpMethod = method
        r.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        r.setValue("Bearer " + s.access, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let prefer { r.setValue(prefer, forHTTPHeaderField: "Prefer") }
        r.httpBody = body
        let (data, response) = try await http.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 {
            throw CloudError(message: "Session expired. Please sign in again.")
        }
        guard (200..<300).contains(code) else {
            let v = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw CloudError(message: (v?["message"] as? String) ?? "Sync failed (\(code)).")
        }
        return data
    }

    /// Calls a database function as the signed-in user. False from the server counts as a failure.
    func call(_ name: String, _ arguments: [String: Any]) async throws {
        let data = try await rest("POST", "rpc/" + name, body: try JSONSerialization.data(withJSONObject: arguments))
        if String(decoding: data, as: UTF8.self) == "false" { throw CloudError(message: "Nothing was changed. Pull to refresh and try again.") }
    }

    /// Calls a database function and returns its answer.
    func value(_ name: String, _ arguments: [String: Any]) async throws -> Any? {
        let data = try await rest("POST", "rpc/" + name, body: try JSONSerialization.data(withJSONObject: arguments))
        return try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    /// The newest pieces in the commons. The whole list is read, so the server never learns what suits whom.
    func commonsPieces() async throws -> [[String: Any]] {
        let data = try await rest("GET", "commons_pieces?select=id,author,title,kind,summary,ideas,published_at,svg,slides,commons_authors(name)&status=eq.live&order=published_at.desc&limit=100")
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    }

    /// The newest cards about good pages on the web, with their drawings (`commons_finds`). All of them are read each time, for the same reason.
    func commonsFinds() async throws -> [[String: Any]] {
        let data = try await rest("GET", "commons_finds?select=id,url,title,source,author,format,minutes,published_on,hook,gist,svg,slides,starts_at,topics&status=eq.live&order=shared_at.desc&limit=60")
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    }

    /// The owner's page in the commons; null until something is there.
    private func readMyPage() async {
        guard let answer = try? await rest("POST", "rpc/commons_my_page", body: Data("{}".utf8)) else { return }
        WorksStore.shared.authorID = (try? JSONSerialization.jsonObject(with: answer, options: .fragmentsAllowed)) as? String
    }

    // MARK: - Sync

    private func cursorKey(_ table: String) -> String { "slowclaw.sync.cursor.\(table)" }

    private func resetCursors() {
        for t in ["journals", "space_items", "atlas_domains", "atlas_pages", "atlas_snippets", "works", "blocks", "block_reactions", "finds", "find_reactions"] { UserDefaults.standard.removeObject(forKey: cursorKey(t)) }
    }

    func schedulePush() {
        guard syncs else { return }
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            // A sync that is already running may have passed this change: try again after it.
            if self.syncing { self.schedulePush() } else { await self.sync() }
        }
    }

    func sync() async {
        if phoneOnly {
            await readMyPage()
            await BookShelf.shared.push()
            return
        }
        guard syncs, !syncing else { return }
        syncing = true
        defer { syncing = false }
        // Accounts signed in before keys existed get linked once, quietly.
        await linkIdentity()
        do {
            try await pull("journals") { rows in for r in rows { if let j = Self.journal(from: r) { self.store.applyRemote(journal: j) } } }
            try await pull("space_items") { rows in for r in rows { if let i = Self.item(from: r) { self.store.applyRemote(item: i) } } }
            let atlas = AtlasStore.shared
            try await pull("atlas_domains") { rows in for r in rows { if let d = AtlasStore.domain(from: r) { atlas.applyRemote(domain: d) } } }
            // Versions before 0.16 did not know where the thinking on an idea stands: read the ideas once more to get it.
            if !UserDefaults.standard.bool(forKey: "slowclaw.sync.ideas-with-thinking") {
                UserDefaults.standard.removeObject(forKey: cursorKey("atlas_pages"))
                UserDefaults.standard.set(true, forKey: "slowclaw.sync.ideas-with-thinking")
            }
            try await pull("atlas_pages") { rows in for r in rows { if let p = AtlasStore.page(from: r) { atlas.applyRemote(page: p) } } }
            try await pull("atlas_snippets") { rows in for r in rows { if let x = AtlasStore.snippet(from: r) { atlas.applyRemote(snippet: x) } } }
            let works = WorksStore.shared
            try await pull("works") { rows in for r in rows { if let w = WorksStore.work(from: r) { works.applyRemote(work: w) } } }
            // Versions before 0.22 did not know when a piece belongs at the top of the Feed: read the blocks once more to get them.
            if !UserDefaults.standard.bool(forKey: "slowclaw.sync.blocks-with-surfaced") {
                UserDefaults.standard.removeObject(forKey: cursorKey("blocks"))
                UserDefaults.standard.set(true, forKey: "slowclaw.sync.blocks-with-surfaced")
            }
            // Blocks can carry a picture, so fetch fewer per page.
            try await pull("blocks", pageSize: 40) { rows in for r in rows { if let b = WorksStore.block(from: r) { works.applyRemote(block: b) } } }
            try await pull("block_reactions") { rows in for r in rows { if let x = WorksStore.reaction(from: r) { works.applyRemote(reaction: x) } } }
            VoiceClipStore.shared.prepareNewest()
            // The agent's last few runs: small, so read them whole each time.
            if let runs = try? await rest("GET", "works_agent_runs?select=id,started_at,finished_at&order=started_at.desc&limit=10"),
               let rows = (try? JSONSerialization.jsonObject(with: runs)) as? [[String: Any]] {
                for r in rows { if let x = WorksStore.run(from: r) { works.applyRemote(run: x) } }
            }
            await readMyPage()
            await BookShelf.shared.push()
            // Discover never holds up the journals: an account without its tables still syncs.
            let discover = DiscoverStore.shared
            try? await pull("finds") { rows in for r in rows { if let f = DiscoverStore.find(from: r) { discover.applyRemote(find: f) } } }
            try? await pull("find_reactions") { rows in for r in rows { if let x = DiscoverStore.reaction(from: r) { discover.applyRemote(reaction: x) } } }
            if let runs = try? await rest("GET", "discover_runs?select=id,started_at,summary,searches&order=started_at.desc&limit=5"),
               let rows = (try? JSONSerialization.jsonObject(with: runs)) as? [[String: Any]] {
                discover.applyRemote(runs: rows.compactMap(DiscoverStore.run(from:)))
            }
            try await push()
            lastSynced = Date()
            UserDefaults.standard.set(lastSynced!.timeIntervalSince1970, forKey: "slowclaw.sync.last")
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }

    /// Downloads one of the owner's clips from the private bucket to a file.
    func downloadClip(_ path: String, to file: URL) async throws {
        let token = try await validSession().access
        var r = URLRequest(url: URL(string: Self.projectURL + "/storage/v1/object/authenticated/slowclaw-works/" + path)!)
        r.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (temporary, response) = try await http.download(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: temporary)
            throw CloudError(message: "Could not load the video.")
        }
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    /// Uploads a voice clip the owner chose to publish. Returns a time that is after the upload by the
    /// server's clock, because the server only publishes a film that is older than the tap.
    func uploadClip(block id: String, file: URL) async throws -> Date {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
        guard size > 0, size < 50_000_000 else { throw CloudError(message: "This clip is too large to publish.") }
        let answer = try await rest("POST", "rpc/works_clip_ticket", body: JSONSerialization.data(withJSONObject: ["p_block": id]))
        guard let ticket = (try? JSONSerialization.jsonObject(with: answer, options: .fragmentsAllowed)) as? String else {
            throw CloudError(message: "Could not upload the clip.")
        }
        var r = URLRequest(url: URL(string: Self.projectURL + "/functions/v1/works-video")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 300
        r.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        r.setValue(ticket, forHTTPHeaderField: "x-upload-ticket")
        r.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await http.upload(for: r, fromFile: file)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw CloudError(message: "Could not upload the clip.") }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let server = http.value(forHTTPHeaderField: "Date").flatMap(format.date(from:)) ?? Date()
        return max(Date(), server.addingTimeInterval(2))
    }

    /// One painted picture of a piece that is about to be published. The server names it by its content, as this iPhone does.
    func uploadPicture(_ data: Data, name: String) async throws {
        var r = URLRequest(url: URL(string: Self.projectURL + "/functions/v1/commons-picture")!)
        r.httpMethod = "POST"
        // The server looks at the picture first.
        r.timeoutInterval = 100
        r.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        r.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        r.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        let (answer, response) = try await http.upload(for: r, from: data)
        let v = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any]
        guard (response as? HTTPURLResponse)?.statusCode == 200, v?["hash"] as? String == name else {
            throw CloudError(message: "A picture could not be uploaded. Try again.", code: v?["error"] as? String)
        }
    }

    private func pull(_ table: String, pageSize: Int = 500, apply: ([[String: Any]]) -> Void) async throws {
        var firstPage = true
        while true {
            var query = "\(table)?select=*&order=synced_at.asc&limit=\(pageSize)"
            if let cursor = UserDefaults.standard.string(forKey: cursorKey(table)) {
                // Re-read a short window before the cursor: a row from a transaction that
                // committed late can carry an earlier synced_at. Re-applying rows is harmless.
                // Only on the first page, so paging always moves forward.
                let since = firstPage
                    ? (CloudDates.parse(cursor).map { CloudDates.format($0.addingTimeInterval(-60)) } ?? cursor)
                    : cursor
                let encoded = since.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? since
                query += "&synced_at=gt.\(encoded)"
            }
            let data = try await rest("GET", query)
            let rows = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
            apply(rows)
            firstPage = false
            if let last = rows.last?["synced_at"] as? String {
                UserDefaults.standard.set(last, forKey: cursorKey(table))
            }
            if rows.count < pageSize { break }
        }
    }

    private func push() async throws {
        guard syncs, let s = session else { return }
        let journals = store.dirtyJournals
        let items = store.dirtyItems
        try await upsert("journals", journals.map { Self.row(from: $0, user: s.userID) })
        try await upsert("space_items", items.map { Self.row(from: $0, user: s.userID) })
        store.markPushed(journals: journals, items: items)
        let atlas = AtlasStore.shared
        let domains = atlas.dirtyDomains, pages = atlas.dirtyPages, snippets = atlas.dirtySnippets
        try await upsert("atlas_domains", domains.map { AtlasStore.row(from: $0, user: s.userID) })
        try await upsert("atlas_pages", pages.map { AtlasStore.row(from: $0, user: s.userID) })
        try await upsert("atlas_snippets", snippets.map { AtlasStore.row(from: $0, user: s.userID) })
        atlas.markPushed(domains: domains, pages: pages, snippets: snippets)
        let reactions = WorksStore.shared.dirtyReactions
        try await upsert("block_reactions", reactions.map { WorksStore.row(from: $0, user: s.userID) })
        WorksStore.shared.markPushed(reactions)
        let found = DiscoverStore.shared.dirtyReactions
        try await upsert("find_reactions", found.map { DiscoverStore.row(from: $0, user: s.userID) })
        DiscoverStore.shared.markPushed(found)
    }

    private func upsert(_ table: String, _ rows: [[String: Any]]) async throws {
        var start = 0
        while start < rows.count {
            let batch = Array(rows[start..<min(start + 200, rows.count)])
            let body = try JSONSerialization.data(withJSONObject: batch)
            _ = try await rest("POST", "\(table)?on_conflict=user_id,id", body: body,
                               prefer: "resolution=merge-duplicates,return=minimal")
            start += 200
        }
    }

    // MARK: - Row mapping

    private static func orNull(_ value: String?) -> Any {
        if let value { return value }
        return NSNull()
    }

    static func row(from j: Journal, user: String?) -> [String: Any] {
        var r: [String: Any] = ["id": j.id, "title": j.title, "body": j.body,
         "created_at": CloudDates.format(j.createdAt),
         "updated_at": CloudDates.format(j.updatedAt), "deleted": j.deleted,
         "about": j.about.map { $0.row as Any } ?? NSNull()]
        if let user { r["user_id"] = user }
        return r
    }

    static func row(from i: SpaceItem, user: String?) -> [String: Any] {
        var r: [String: Any] = ["id": i.id, "space_id": i.spaceID, "journal_id": orNull(i.journalID),
         "kind": i.kind.rawValue, "text": i.text, "done": i.done,
         "created_at": CloudDates.format(i.createdAt), "updated_at": CloudDates.format(i.updatedAt),
         "deleted": i.deleted]
        if let user { r["user_id"] = user }
        return r
    }

    static func journal(from r: [String: Any]) -> Journal? {
        guard let id = r["id"] as? String,
              let created = CloudDates.parse(r["created_at"] as? String),
              let updated = CloudDates.parse(r["updated_at"] as? String) else { return nil }
        return Journal(id: id, title: r["title"] as? String ?? "", body: r["body"] as? String ?? "",
                       transcript: nil, audioPath: nil, moreAudio: nil, createdAt: created, updatedAt: updated,
                       status: .ready, organized: false, deleted: r["deleted"] as? Bool ?? false, dirty: false,
                       about: JournalContext(row: r["about"]))
    }

    static func item(from r: [String: Any]) -> SpaceItem? {
        guard let id = r["id"] as? String,
              let kind = ItemKind(rawValue: r["kind"] as? String ?? ""),
              let created = CloudDates.parse(r["created_at"] as? String),
              let updated = CloudDates.parse(r["updated_at"] as? String) else { return nil }
        return SpaceItem(id: id, spaceID: r["space_id"] as? String ?? "", journalID: r["journal_id"] as? String, kind: kind,
                         text: r["text"] as? String ?? "", done: r["done"] as? Bool ?? false,
                         createdAt: created, updatedAt: updated, deleted: r["deleted"] as? Bool ?? false, dirty: false)
    }
}

/// Postgres timestamps come back with microseconds and an offset; normalize to milliseconds.
enum CloudDates {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func format(_ date: Date) -> String { withFraction.string(from: date) }

    static func parse(_ raw: String?) -> Date? {
        guard var s = raw, !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: " ", with: "T")
        s = s.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        if s.hasSuffix("+00") { s += ":00" }
        return withFraction.date(from: s) ?? plain.date(from: s)
    }
}
