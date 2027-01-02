import AVFoundation
import UIKit
import XCTest
@testable import SlowClaw

// MARK: - Nostr

final class NostrTests: XCTestCase {
    private let secret: [UInt8] = Array(repeating: 0, count: 31) + [3]
    private let pubkey = "f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9"

    func testPublicKeyMatchesBIP340Vector() throws {
        XCTAssertEqual(try NostrIdentity.publicKey(for: secret), pubkey)
    }

    func testBech32() throws {
        let pk = try XCTUnwrap(Hex.bytes(pubkey))
        XCTAssertEqual(Bech32.encode(pk, prefix: "npub"), "npub1lycg5qvjtrp3qjf5f7zl382j9x6nrjz9sdhenvyxq8c3808qxmus6gq266")
        let nsec = Bech32.encode(secret, prefix: "nsec")
        XCTAssertEqual(nsec, "nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqps52s3re")
        XCTAssertEqual(Bech32.decodeSecret(nsec), secret)
        XCTAssertNil(Bech32.decodeSecret("nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqps52s3rf"))
    }

    /// Same event the server-side verifier (noble-curves) reconstructs and hashes.
    func testNIP98EventIDMatchesServer() {
        let url = "https://docmtelcjyvfyjlujibb.supabase.co/functions/v1/cloud-login"
        let tags = [["u", url], ["method", "POST"],
                    ["payload", "5b71cbedb6b4ee089192812d2a18d5b86010299e51677e6478f4fdcca06be6db"]]
        let serialized = String(decoding: NostrIdentity.serialize(pubkey: pubkey, createdAt: 1793800000, kind: 27235, tags: tags, content: ""), as: UTF8.self)
        XCTAssertEqual(serialized, #"[0,"f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9",1793800000,27235,[["u","https://docmtelcjyvfyjlujibb.supabase.co/functions/v1/cloud-login"],["method","POST"],["payload","5b71cbedb6b4ee089192812d2a18d5b86010299e51677e6478f4fdcca06be6db"]],""]"#)
        XCTAssertEqual(Hex.string(NostrIdentity.eventID(pubkey: pubkey, createdAt: 1793800000, kind: 27235, tags: tags, content: "")),
                       "b241e3f173495054ab09d293672e2de2c5e438f13d999c53feaf6f9fc2242dd9")
    }

    func testSignAndVerify() throws {
        let hash = Array(repeating: UInt8(7), count: 32)
        let sig = try NostrIdentity.sign(hash: hash, secret: secret)
        XCTAssertEqual(sig.count, 128)
        XCTAssertTrue(NostrIdentity.verify(signature: sig, hash: hash, publicKey: pubkey))
        XCTAssertFalse(NostrIdentity.verify(signature: sig, hash: Array(repeating: 8, count: 32), publicKey: pubkey))
    }

    func testBrowserCodes() {
        let id = String(repeating: "a", count: 64), key = String(repeating: "b", count: 64)
        XCTAssertEqual(BrowserCode.parse(#"{"type":"slowclaw-cloud","id":"\#(id)","key":"\#(key)","expires":1800000000}"#),
                       .cloud(id: id, key: key, expires: 1800000000))
        XCTAssertEqual(BrowserCode.parse(#"{"type":"slowclaw-local","id":"\#(String(repeating: "c", count: 32))"}"#),
                       .local(id: String(repeating: "c", count: 32)))
        XCTAssertNil(BrowserCode.parse("https://example.com"))
        XCTAssertNil(BrowserCode.parse(#"{"type":"slowclaw-cloud","id":"zz","key":"\#(key)","expires":1}"#))
    }
}

// MARK: - Embeddings

final class MiniLMTests: XCTestCase {
    /// Same tokens and vectors as the Python prototype.
    func testMatchesPrototypeGoldenVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "minilm-golden", withExtension: "json"))
        let gold = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let texts = try XCTUnwrap(gold["texts"] as? [String])
        let ids = try XCTUnwrap(gold["ids"] as? [[Int]])
        let vectors = try XCTUnwrap(gold["vectors"] as? [[Double]])
        let model = try XCTUnwrap(MiniLM.shared, "bundled model missing")
        for (i, text) in texts.enumerated() {
            XCTAssertEqual(model.encode(text), ids[i], "tokens differ for: \(text)")
            let v = model.embed(text)
            let cos = zip(v, vectors[i]).reduce(0) { $0 + Double($1.0) * $1.1 }
            XCTAssertGreaterThan(cos, 0.999, "vector differs for: \(text)")
        }
    }

    func testMeaningIsSeparated() throws {
        let m = try XCTUnwrap(MiniLM.shared)
        let a = m.embed("I meditate to watch my cravings without reacting.")
        let b = m.embed("Vipassana teaches observing sensations with equanimity.")
        let c = m.embed("GPU shortages and the AI investment bubble.")
        XCTAssertGreaterThan(AtlasStore.dot(a, b), AtlasStore.dot(a, c) + 0.2)
    }
}

// MARK: - To-dos

final class BackupTests: XCTestCase {
    private func journal(_ id: String, _ body: String, at: Double, deleted: Bool = false) -> [String: Any] {
        ["id": id, "title": "", "body": body, "createdAt": 1.0, "updatedAt": at, "status": "ready", "organized": true, "deleted": deleted, "dirty": false]
    }

    func testJoiningKeepsTheNewerVersionAndDeletions() throws {
        let here: [String: Any] = ["version": 1, "journals": [journal("a", "new", at: 5), journal("b", "", at: 5, deleted: true)], "mapped": ["a": 1]]
        let old: [String: Any] = ["version": 0, "journals": [journal("a", "old", at: 2), journal("b", "back", at: 2), journal("c", "only there", at: 2)], "mapped": ["a": 0, "c": 1]]
        let all = try XCTUnwrap(Backup.merged(here, old) as? [String: Any])
        let rows = try XCTUnwrap(all["journals"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["body"] as? String }, ["new", "", "only there"])
        XCTAssertEqual(all["version"] as? Int, 1)
        XCTAssertEqual(all["mapped"] as? [String: Int], ["a": 1, "c": 1])
    }

    func testNoConsentOrSignInIsCarriedOver() {
        XCTAssertTrue(Backup.keeps("slowclaw.open.read"))
        for key in ["slowclaw.open.enabled", "slowclaw.open.private", "slowclaw.open.makers", "slowclaw.local.tokens", "slowclaw.nostr.linked-account", "slowclaw.lock", "AppleLanguages"] {
            XCTAssertFalse(Backup.keeps(key), key)
        }
    }

    /// Whoever turned the Feed on before there was a painter is asked first, and Private AI wins over a yes.
    @MainActor
    func testNothingIsPaintedWithoutAYes() async {
        let d = UserDefaults.standard
        let before = [OpenModel.makersKey, OpenModel.privateKey].map { ($0, d.object(forKey: $0)) }
        defer { before.forEach { d.set($0.1, forKey: $0.0) } }
        d.removeObject(forKey: OpenModel.makersKey)
        d.set(false, forKey: OpenModel.privateKey)
        XCTAssertFalse(OpenModel.mayPaint)
        do { _ = try await OpenModel.paint("A bench", like: nil); XCTFail("painted without a yes") } catch { XCTAssertEqual(error as? OpenModel.Cannot, .notHere) }
        do { _ = try await OpenModel.speak(["Hello"], voice: "af_heart"); XCTFail("spoken without a yes") } catch { XCTAssertEqual(error as? OpenModel.Cannot, .notHere) }
        d.set(true, forKey: OpenModel.makersKey)
        XCTAssertTrue(OpenModel.mayPaint)
        // The one yes names everyone who gets something.
        for name in ["DeepInfra", "OpenRouter", "Microsoft Azure", "Together"] { XCTAssertTrue(OpenModel.welcomeInShort(.hosted).contains(name), name) }
        d.set(true, forKey: OpenModel.privateKey)
        XCTAssertFalse(OpenModel.mayPaint)
    }

    /// Made on one iPhone, restored on an empty one, with everything in it.
    @MainActor
    func testABackupComesBackWhole() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("old"), sound = root.appendingPathComponent("sound"), new = root.appendingPathComponent("new"), newSound = root.appendingPathComponent("newSound")
        for f in [old, sound] { try fm.createDirectory(at: f, withIntermediateDirectories: true) }
        let store = try JSONSerialization.data(withJSONObject: ["version": 1, "journals": [journal("a", "Hello", at: 5)], "items": [Any]()])
        XCTAssertTrue(Store.reads(store))
        try store.write(to: old.appendingPathComponent("store.json"))
        let audio = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try audio.write(to: sound.appendingPathComponent("journal_1.m4a"))
        for (folder, name, text) in [(old, "one.jpg", "theirs"), (old, "two.jpg", "theirs"), (new, "two.jpg", "here")] {
            try fm.createDirectory(at: folder.appendingPathComponent("made"), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appendingPathComponent("made/" + name))
        }

        let file = try Backup.make(data: old, recordings: sound, settings: ["slowclaw.open.read": ["a": 1], "slowclaw.lock": true], entries: 1, version: "1", into: root)
        let opened = try Backup.open(file)
        XCTAssertEqual(opened.manifest.entries, 1)
        XCTAssertEqual(opened.manifest.recordings, 1)
        let suite = "backup-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); Backup.discard(opened.folder) }
        Backup.add(opened.folder, data: new, recordings: newSound, defaults: defaults)
        XCTAssertEqual(try Data(contentsOf: newSound.appendingPathComponent("journal_1.m4a")), audio)
        XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("made/one.jpg")), Data("theirs".utf8), "Painted pictures come along")
        XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("made/two.jpg")), Data("here".utf8), "Nothing is overwritten")
        let back = try JSONSerialization.jsonObject(with: Data(contentsOf: new.appendingPathComponent("store.json"))) as? [String: Any]
        XCTAssertEqual((back?["journals"] as? [[String: Any]])?.first?["body"] as? String, "Hello")
        XCTAssertEqual(defaults.dictionary(forKey: "slowclaw.open.read") as? [String: Int], ["a": 1])
        XCTAssertNil(defaults.persistentDomain(forName: suite)?["slowclaw.lock"])
    }

    func testAnotherFileIsRefused() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aar")
        try Data("not a backup".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try Backup.open(file))
    }
}

final class AppLockTests: XCTestCase {
    func testLocksAfterAMinuteAway() {
        let left = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(AppLock.shouldLock(leftAt: nil, now: left))
        XCTAssertFalse(AppLock.shouldLock(leftAt: left, now: left.addingTimeInterval(20)))
        XCTAssertTrue(AppLock.shouldLock(leftAt: left, now: left.addingTimeInterval(60)))
        XCTAssertTrue(AppLock.shouldLock(leftAt: left, now: left.addingTimeInterval(-5)), "the clock was set back")
    }
}

final class TodoTests: XCTestCase {
    func testOnlyPlainStatementsBecomeTodos() {
        XCTAssertEqual(BasicCleanup.todoSentences(in: "So I need to call user_a. Remember to buy bread! Yeah, and I still have to book the train."),
                       ["Call user_a", "Buy bread", "Book the train"])
        XCTAssertEqual(BasicCleanup.todoSentences(in: "They were lucky, I should say. Just a note if I want to use it someday. That is a thing that I have to record."), [])
    }

    /// Used to need a space: without one, to-dos were dropped.
    @MainActor
    func testATodoNeedsNoSpaceAndIsAddedOnce() throws {
        let store = Store.shared
        let text = "Call user_a " + UUID().uuidString, journal = "journal_" + UUID().uuidString
        let item = try XCTUnwrap(store.addTodo(text, journalID: journal))
        defer { store.updateItem(item.id) { $0.deleted = true } }
        XCTAssertTrue(store.openTodos.contains { $0.id == item.id })
        XCTAssertNil(store.addTodo(text))
        store.updateItem(item.id) { $0.done = true }
        XCTAssertFalse(store.openTodos.contains { $0.id == item.id })
        XCTAssertNil(store.addTodo(text, journalID: journal), "reading the entry again must not bring it back")
        let row = CloudSync.row(from: item, user: nil)
        XCTAssertEqual(row["space_id"] as? String, "")
        XCTAssertEqual(CloudSync.item(from: row)?.text, text)
    }

    @MainActor
    func testEntriesSavedWithASpaceStillOpen() throws {
        let json = #"{"id":"j1","title":"t","body":"b","spaceID":"space_1","createdAt":0,"updatedAt":0,"status":"ready","organized":true,"deleted":false,"dirty":false}"#
        let j = try JSONDecoder().decode(Journal.self, from: Data(json.utf8))
        XCTAssertEqual(j.body, "b")
        XCTAssertNil(CloudSync.row(from: j, user: nil)["space_id"], "an older entry's space is left alone in the cloud")
    }
}

// MARK: - Discover

final class DiscoverTests: XCTestCase {
    private func row(_ extra: [String: Any] = [:]) -> [String: Any] {
        var r: [String: Any] = ["id": "find_1", "role": "challenge", "page_ids": ["idea_1"], "title": "The other side",
                                "url": "https://example.com/a", "source": "Example Review", "author": "user_a", "format": "essay",
                                "minutes": 12, "published_on": "2016-11-21",
                                "created_at": "2026-12-23T10:00:00.123456+00:00", "updated_at": "2026-12-23T10:00:00Z"]
        for (k, v) in extra { r[k] = v }
        return r
    }

    func testFindFromRow() throws {
        let f = try XCTUnwrap(DiscoverStore.find(from: row()))
        XCTAssertEqual(f.role, .challenge)
        XCTAssertEqual(f.pageIDs, ["idea_1"])
        XCTAssertEqual(f.link?.host, "example.com")
        XCTAssertTrue(f.details.hasPrefix("Example Review · user_a · Essay · 12 min read"))
        XCTAssertTrue(f.details.contains("2016"))
        XCTAssertNil(DiscoverStore.find(from: row(["role": "other"])))
    }

    func testOnlyHttpsFindsCanBeOpened() {
        XCTAssertNil(DiscoverStore.find(from: row(["url": "javascript:alert(1)"]))?.link)
        XCTAssertNil(DiscoverStore.find(from: row(["url": "http://example.com"]))?.link)
    }

    func testAFindFromTheCommonsKeepsItsPiece() throws {
        let f = try XCTUnwrap(DiscoverStore.find(from: row(["commons_id": "four-chairs-0a1b2c"])))
        XCTAssertEqual(f.commonsID, "four-chairs-0a1b2c")
        XCTAssertEqual(DiscoverStore.row(from: f)["commons_id"] as? String, "four-chairs-0a1b2c")
        XCTAssertNil(DiscoverStore.find(from: row())?.commonsID)
    }

    private let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1080 1350"><rect width="9" height="9"/></svg>"#

    func testACardHasItsHookPicturesAndStart() throws {
        let f = try XCTUnwrap(DiscoverStore.find(from: row(["hook": "Look at this", "svg": svg, "slides": [svg, svg], "starts_at": 125, "surprise": true, "page_ids": [String]()])))
        XCTAssertEqual(f.headline, "Look at this")
        XCTAssertTrue(f.drawing.isSlideshow)
        XCTAssertEqual(f.drawing.pictures.count, 3)
        XCTAssertEqual(f.startsAt, 125)
        XCTAssertTrue(f.isSurprise)
        let r = DiscoverStore.row(from: f)
        XCTAssertEqual(r["starts_at"] as? Int, 125)
        XCTAssertEqual((r["slides"] as? [String])?.count, 2)

        let bad = try XCTUnwrap(DiscoverStore.find(from: row(["svg": "<svg onload=\"a()\"></svg>", "slides": [svg]])))
        XCTAssertNil(bad.svg)
        XCTAssertNil(bad.slides)
        XCTAssertEqual(bad.headline, bad.title)
    }

    func testFindsSavedByAnEarlierVersionStillOpen() throws {
        let f = try XCTUnwrap(DiscoverStore.find(from: row()))
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(f)) as? [String: Any])
        for key in ["hook", "svg", "slides", "startsAt", "surprise"] { saved[key] = nil }
        let back = try JSONDecoder().decode(Find.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertEqual(back.id, f.id)
        XCTAssertFalse(back.isSurprise)
    }

    func testYouTubeAddresses() {
        for a in ["https://www.youtube.com/watch?v=abcdefghi_-&t=3", "https://youtu.be/abcdefghi_-?si=x", "https://youtube.com/shorts/abcdefghi_-"] {
            XCTAssertEqual(YouTube.id(a), "abcdefghi_-", a)
        }
        for a in ["http://www.youtube.com/watch?v=abcdefghi_-", "https://www.youtube.com/@user_a", "https://example.com/watch?v=abcdefghi_-", "https://www.youtube.com/watch?v=a\"onload=1"] {
            XCTAssertNil(YouTube.id(a), a)
        }
        XCTAssertEqual(YouTube.clock(125), "2:05")
        XCTAssertEqual(YouTube.clock(3725), "1:02:05")
    }

    func testNewCardsComeBeforeTheEnd() {
        let finds = ["a", "b", "c"].compactMap { DiscoverStore.find(from: row(["id": $0])) }
        let parts = DiscoverStore.split(finds, before: ["b"])
        XCTAssertEqual(parts.new.map(\.id), ["a", "c"])
        XCTAssertEqual(parts.earlier.map(\.id), ["b"])
    }

    @MainActor
    func testAReplyKeepsItsCard() throws {
        let f = try XCTUnwrap(DiscoverStore.find(from: row(["gist": "What it says", "question": "And you?"])))
        let j = Journal(id: "j1", title: "", body: "My own words", transcript: nil, audioPath: nil, moreAudio: nil, createdAt: Date(), updatedAt: Date(),
                        status: .ready, organized: false, deleted: false, dirty: true, about: JournalContext(f))
        let r = CloudSync.row(from: j, user: nil)
        XCTAssertEqual((r["about"] as? [String: Any])?["find_id"] as? String, "find_1")
        let back = try XCTUnwrap(CloudSync.journal(from: r))
        XCTAssertEqual(back.about, j.about)
        XCTAssertEqual(back.body, "My own words")
        let told = try XCTUnwrap(back.about?.forModel)
        XCTAssertTrue(told.contains("not the person's words"))
        XCTAssertTrue(told.contains("And you?"))
        XCTAssertNil(JournalContext(row: NSNull()))
    }

    func testCommonsPagesHaveSafeAddresses() {
        XCTAssertEqual(Commons.page("four-chairs-0a1b2c")?.absoluteString, "https://slowclaw.social/commons/four-chairs-0a1b2c/")
        XCTAssertNil(Commons.page("../secret"))
        XCTAssertNil(Commons.page(""))
        XCTAssertNil(Commons.page(nil))
    }

    func testRankedFindsComeFirst() {
        let finds = [row(["id": "new"]), row(["id": "second", "rank": 2]),
                     row(["id": "old", "created_at": "2026-12-01T10:00:00Z"]), row(["id": "first", "rank": 1])]
            .compactMap { DiscoverStore.find(from: $0) }
        XCTAssertEqual(finds.sorted(by: DiscoverStore.inOrder).map(\.id), ["first", "second", "new", "old"])
    }

    func testReactionRowsRoundTrip() throws {
        let at = Date(timeIntervalSince1970: 1_790_000_000)
        let x = FindReaction(id: "r1", findID: "find_1", kind: .opened, note: "", seconds: 95, createdAt: at, updatedAt: at,
                             deleted: false, dirty: true)
        let r = DiscoverStore.row(from: x, user: "u1")
        XCTAssertEqual(r["user_id"] as? String, "u1")
        let back = try XCTUnwrap(DiscoverStore.reaction(from: r))
        XCTAssertEqual(back.seconds, 95)
        XCTAssertEqual(back.kind, .opened)
        XCTAssertFalse(back.dirty)
    }

    @MainActor
    func testKeepingAndTurningDown() throws {
        let store = DiscoverStore()
        let f = try XCTUnwrap(DiscoverStore.find(from: row(["id": "find_" + UUID().uuidString])))
        store.applyRemote(find: f)
        store.toggle(.up, f)
        XCTAssertTrue(store.kept.contains { $0.id == f.id })
        store.toggle(.down, f)
        XCTAssertFalse(store.visible.contains { $0.id == f.id })
        XCTAssertFalse(store.has(.up, f.id), "one answer at a time")
        store.toggle(.down, f)
        XCTAssertTrue(store.visible.contains { $0.id == f.id })
        store.markOpened(f)
        store.markOpened(f, seconds: 60)
        XCTAssertEqual(store.opened.filter { $0.id == f.id }.map(\.seconds), [60])
    }

    func testEarlierReadingIsKept() {
        let old = Data(#"{"topics":[],"cards":[],"history":[{"url":"https://example.com/a","title":"T","source":"S","topic":"x","openedAt":0,"seconds":61}]}"#.utf8)
        XCTAssertEqual(DiscoverStore.earlierReading(from: old).map(\.title), ["T"])
        XCTAssertTrue(DiscoverStore.earlierReading(from: Data("nonsense".utf8)).isEmpty)
    }
}

// MARK: - Local server

final class LocalServerTests: XCTestCase {
    func testParsesRequests() {
        let get = Data("GET /api/data?x=1 HTTP/1.1\r\nHost: a\r\nAuthorization: Bearer t\r\n\r\n".utf8)
        guard case let .done(r, consumed) = HTTPRequest.parse(get) else { return XCTFail() }
        XCTAssertEqual(r.path, "/api/data")
        XCTAssertEqual(r.query["x"], "1")
        XCTAssertEqual(r.headers["authorization"], "Bearer t")
        XCTAssertEqual(consumed, get.count)

        let partial = Data("POST /api/save HTTP/1.1\r\nContent-Length: 5\r\n\r\nab".utf8)
        guard case .incomplete = HTTPRequest.parse(partial) else { return XCTFail() }
        guard case let .done(post, _) = HTTPRequest.parse(partial + Data("cde".utf8)) else { return XCTFail() }
        XCTAssertEqual(String(decoding: post.body, as: UTF8.self), "abcde")

        guard case .invalid = HTTPRequest.parse(Data("nonsense\r\n\r\n".utf8)) else { return XCTFail() }
    }

    @MainActor
    func testDataNeedsAPairedBrowser() {
        let r = HTTPRequest(method: "GET", path: "/api/data", query: [:], headers: ["authorization": "Bearer nope"], body: Data())
        XCTAssertEqual(LocalServer.shared.handle(r).status, 401)
        let mode = HTTPRequest(method: "GET", path: "/mode.js", query: [:], headers: [:], body: Data())
        XCTAssertTrue(String(decoding: LocalServer.shared.handle(mode).body, as: UTF8.self).contains("local"))
        let escape = HTTPRequest(method: "GET", path: "/../Info.plist", query: [:], headers: [:], body: Data())
        XCTAssertEqual(LocalServer.shared.handle(escape).status, 404)
    }
}

// MARK: - Atlas

final class AtlasTests: XCTestCase {
    func testShortlistKeepsTheClosestAboveTheFloor() {
        let now = Date()
        func page(_ id: String) -> AtlasPage {
            AtlasPage(id: id, domainID: nil, parentID: nil, title: id, kind: "", status: .spark, summary: "", links: [],
                      createdAt: now, updatedAt: now, deleted: false, dirty: false)
        }
        let scored = [AtlasStore.Candidate(page: page("a"), score: 0.31), AtlasStore.Candidate(page: page("b"), score: 0.62),
                      AtlasStore.Candidate(page: page("c"), score: 0.1), AtlasStore.Candidate(page: page("d"), score: 0.45)]
        XCTAssertEqual(AtlasStore.top(scored, limit: 2).map(\.page.id), ["b", "d"])
        XCTAssertEqual(AtlasStore.top(scored, limit: 8).map(\.page.id), ["b", "d", "a"])
        XCTAssertEqual(AtlasAI.rules(AtlasStore.top(scored, limit: 8)).pageIDs, ["b"])
    }

    func testPathRaisesButNeverLowersAScore() {
        XCTAssertEqual(AtlasStore.combined(own: 0.3, path: nil), 0.3)
        XCTAssertEqual(AtlasStore.combined(own: 0.3, path: 0.7), 0.5, accuracy: 0.0001)
        XCTAssertEqual(AtlasStore.combined(own: 0.6, path: 0.2), 0.6)
    }

    func testRowsRoundTrip() throws {
        let t = Date(timeIntervalSince1970: 1_797_000_000)
        let page = AtlasPage(id: "zp-book", domainID: "moneyless-world", parentID: "moneyless-world", title: "Zero Profit",
                             kind: "Book", status: .deadEnd, summary: "A book.", links: [AtlasLink(label: "Site", url: "https://example.com")],
                             createdAt: t, updatedAt: t, deleted: false, dirty: true)
        let back = try XCTUnwrap(AtlasStore.page(from: AtlasStore.row(from: page, user: "user_a")))
        XCTAssertEqual(back.status, .deadEnd)
        XCTAssertEqual(back.links, page.links)
        XCTAssertEqual(back.parentID, "moneyless-world")
        XCTAssertFalse(back.dirty)
        let snip = AtlasSnippet(id: "snip_j1", journalID: "j1", pageIDs: ["zp-book", "zp-store"], type: .learning, text: "Learned it.",
                                reflection: "", at: t, createdAt: t, updatedAt: t, deleted: false, dirty: true)
        let row = AtlasStore.row(from: snip, user: nil)
        XCTAssertEqual(row["type"] as? String, "learning")
        let s = try XCTUnwrap(AtlasStore.snippet(from: row))
        XCTAssertEqual(s.pageIDs, ["zp-book", "zp-store"])
        XCTAssertEqual(s.at, t)
    }

    func testTheAgentsTextIsReadButNeverUploaded() throws {
        let t = Date(timeIntervalSince1970: 1_797_000_000)
        var page = AtlasPage(id: "x", domainID: nil, parentID: nil, title: "x", kind: "", status: .spark, summary: "", links: [],
                             createdAt: t, updatedAt: t, deleted: false, dirty: false)
        page.thinking = "I hold this now."
        XCTAssertEqual(AtlasStore.row(from: page, user: "user_a")["thinking"] as? String, "I hold this now.")
        XCTAssertEqual(try XCTUnwrap(AtlasStore.page(from: AtlasStore.row(from: page, user: nil))).thinking, "I hold this now.")
    }

    func testGuessesByRuleSaySo() {
        XCTAssertTrue(AtlasAI.rules([]).byRule)
        XCTAssertFalse(AtlasAI.Choice(pageIDs: [], type: .note, summary: "").byRule)
    }

    func testOnlyHttpsLinksAreShown() {
        let page = AtlasPage(id: "x", domainID: nil, parentID: nil, title: "x", kind: "", status: .spark, summary: "",
                             links: [AtlasLink(label: "ok", url: "https://example.com"), AtlasLink(label: "bad", url: "javascript:alert(1)"),
                                     AtlasLink(label: "plain", url: "http://example.com")],
                             createdAt: Date(), updatedAt: Date(), deleted: false, dirty: false)
        XCTAssertEqual(page.safeLinks.map(\.label), ["ok"])
    }

    @MainActor
    func testLinkParsingAndHelpers() {
        XCTAssertEqual(IdeaDetailView.parseLinks("Repo | https://example.com/r\nhttps://example.com\njavascript:x\nNotes | ftp://x"),
                       [AtlasLink(label: "Repo", url: "https://example.com/r"), AtlasLink(label: "", url: "https://example.com")])
        XCTAssertEqual(AtlasStore.slug("Films & stories", existing: []), "films-and-stories")
        XCTAssertEqual(AtlasStore.slug("Apps", existing: ["apps"]), "apps-2")
        XCTAssertEqual(AtlasStore.excerpt("One. Two.  Three"), "One. Two. Three")
        XCTAssertTrue(AtlasStore.excerpt(String(repeating: "word ", count: 100)).hasSuffix("…"))
    }
}

// MARK: - Re-transcribe

final class RetranscribeTests: XCTestCase {
    func testReplacesOnlyTheChosenRecording() {
        let body = "First part.\n\n— Continued 20 Dec 2026 at 09:00 —\n\nSecond part.\n\n— Continued 20 Dec 2026 at 10:00 —\n\nThird."
        XCTAssertEqual(Processor.replacingPart(1, of: body, parts: 3, with: "New second."),
                       "First part.\n\n— Continued 20 Dec 2026 at 09:00 —\n\nNew second.\n\n— Continued 20 Dec 2026 at 10:00 —\n\nThird.")
        XCTAssertEqual(Processor.replacingPart(0, of: body, parts: 3, with: "New first.")?.hasPrefix("New first.\n\n— Continued"), true)
    }

    func testRefusesWhenSectionsNoLongerMatch() {
        let edited = "First part, with the marker removed by hand. Second part."
        XCTAssertNil(Processor.replacingPart(1, of: edited, parts: 2, with: "x"))
        XCTAssertNil(Processor.replacingPart(3, of: "a\n\n— Continued now —\n\nb", parts: 2, with: "x"))
    }

    func testTheCarefulTranscriptOnlyReplacesWhatItCanStandFor() {
        XCTAssertTrue(Processor.canReplace("", with: "hello"))
        XCTAssertTrue(Processor.canReplace("I went too the see", with: "I went to the sea."))
        XCTAssertFalse(Processor.canReplace("one two three four five", with: "one two"))
        XCTAssertFalse(Processor.canReplace("one", with: ""))
        XCTAssertTrue(Processor.sameWords("One two.\nThree", " One two. Three "))
    }

    func testReplacesTheWordsHeardWhileRecording() {
        XCTAssertEqual(Processor.replacingLast("\n\nb", in: "a\n\nb", with: "\n\nB"), "a\n\nB")
        XCTAssertEqual(Processor.replacingLast("", in: "a", with: "\n\nB"), "a\n\nB")
        XCTAssertEqual(Processor.replacingLast("\n\nb", in: "a, edited", with: "\n\nB"), "a, edited")
    }

    func testListensForTheLanguageOfTheIPhone() {
        let supported = ["en_AU", "en_GB", "en_IN", "en_US", "de_AT", "de_DE", "pt_BR"].map { Locale(identifier: $0) }
        func pick(_ preferred: String...) -> String? { Transcriber.locale(from: supported, preferred: preferred)?.identifier }
        XCTAssertEqual(pick("en-IN", "en-TH"), "en_IN")
        XCTAssertEqual(pick("en-TH"), "en_US")
        XCTAssertEqual(pick("en-TH", "en-GB"), "en_GB")
        XCTAssertEqual(pick("de-TH", "en-TH"), "de_DE")
        XCTAssertEqual(pick("th-TH", "en-TH"), "en_US")
        XCTAssertNil(pick("th-TH"))
    }
}

final class ImportAndDiscoverTests: XCTestCase {
    func testImportedRecordingTitles() {
        XCTAssertEqual(AudioImport.title(for: "New Recording 12"), "")
        XCTAssertEqual(AudioImport.title(for: "Recording 3"), "")
        XCTAssertEqual(AudioImport.title(for: "Walk by the river"), "Walk by the river")
    }

    /// Continued recordings and the files with the words used to stay behind.
    @MainActor
    func testDeletingAnEntryRemovesAllItsFiles() throws {
        let store = Store.shared, fm = FileManager.default, id = "journal_" + UUID().uuidString
        let dir = AudioRecorder.recordingsDirectory()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let audio = [1, 2].map { dir.appendingPathComponent("\(id)-\($0).m4a") }
        let files = audio + audio.map(TimedTranscriptStore.url(for:))
        for f in files { try Data("x".utf8).write(to: f) }
        defer { files.forEach { try? fm.removeItem(at: $0) } }
        store.addJournal(title: "t", body: "b", audioPath: AudioRecorder.documentsRelativePath(for: audio[0]), id: id)
        store.updateJournal(id) { $0.moreAudio = AudioRecorder.documentsRelativePath(for: audio[1]).map { [$0] } }
        XCTAssertEqual(store.journal(id)?.audioPaths.count, 2)

        store.deleteJournal(id)
        XCTAssertEqual(files.filter { fm.fileExists(atPath: $0.path) }, [])
        // A transcript that comes too late.
        store.updateJournal(id) { $0.body = "late words" }
        XCTAssertEqual(store.journal(id)?.body, "")

        // What earlier versions left.
        for f in files { try Data("x".utf8).write(to: f) }
        store.removeLeftoverAudio()
        XCTAssertEqual(files.filter { fm.fileExists(atPath: $0.path) }, [])
    }

    /// The open model reads entries of 12 words and more, and these are not entries.
    @MainActor
    func testPlaceholdersAreTooShortToBeRead() {
        for text in [Processor.nothingHeard, Processor.speechOff] {
            XCTAssertLessThan(text.split(whereSeparator: \.isWhitespace).count, 12)
        }
    }

    /// Every recording shared at once becomes an entry, also when two have the same name.
    @MainActor
    func testSharingSeveralRecordingsSavesEachOnce() async throws {
        let before = Set(Store.shared.journals.map(\.id))
        defer {
            for j in Store.shared.journals where !before.contains(j.id) { Store.shared.deleteJournal(j.id) }
            SharedInbox.waiting().forEach { SharedInbox.remove($0.id) }
        }
        let made = Date(timeIntervalSince1970: 1_700_000_000)
        // Longer than one part, and not a round number of parts.
        func audio(_ parts: Int) -> Data { Data((0..<(SharedInbox.partSize * parts + 77)).map { _ in UInt8.random(in: 0...255) }) }
        func share(_ name: String, _ data: Data) throws {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try data.write(to: file)
            try SharedInbox.add(file, name: name + ".m4a", recordedAt: made)
        }
        let hill = audio(4)
        try share("River", audio(1))
        try share("River", audio(2))
        try share("Hill", hill)
        XCTAssertEqual(SharedInbox.waiting().count, 3)
        let first = await AudioImport.saveShared()
        XCTAssertEqual(first, 3)
        let added = Store.shared.journals.filter { !before.contains($0.id) }
        XCTAssertEqual(added.map(\.title).sorted(), ["Hill", "River", "River"])
        XCTAssertTrue(added.allSatisfy { abs($0.createdAt.timeIntervalSince(made)) < 1 })
        let saved = try XCTUnwrap(AudioRecorder.absoluteURL(forMediaRelativePath: added.first { $0.title == "Hill" }?.audioPath))
        XCTAssertEqual(try Data(contentsOf: saved), hill)
        XCTAssertEqual(SharedInbox.waiting(), [])

        // Sharing one of them again adds nothing and leaves nothing behind.
        try share("Hill", hill)
        let again = await AudioImport.saveShared()
        XCTAssertEqual(again, 0)
        XCTAssertEqual(SharedInbox.waiting(), [])
    }

    /// Several long recordings at once: about 60 MB, two hours of voice memos.
    func testLongRecordingsFitThroughTheHandOver() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let back = file.appendingPathExtension("back")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: back)
            SharedInbox.waiting().forEach { SharedInbox.remove($0.id) }
        }
        let data = Data(repeating: 7, count: 20_000_000)
        try data.write(to: file)
        for n in 1...3 { try SharedInbox.add(file, name: "Long \(n).m4a", recordedAt: .now) }
        let waiting = SharedInbox.waiting()
        XCTAssertEqual(waiting.count, 3)
        for recording in waiting {
            try? FileManager.default.removeItem(at: back)
            try SharedInbox.write(recording, to: back)
            XCTAssertEqual(try Data(contentsOf: back), data)
        }
    }
}

final class WorksTests: XCTestCase {
    private let d0 = Date(timeIntervalSince1970: 1_000_000)

    func testBlockRowsAndUnsafeImagesAreDropped() {
        let row: [String: Any] = ["id": "b1", "work_id": "w1", "title": "Scene 1", "stage": "image", "body": "Text",
                                  "revised_at": "2026-12-20T10:00:00Z", "history": [["at": "2026-12-19T10:00:00Z", "body": "Old"]],
                                  "image": "data:image/svg+xml;base64,PHN2Zz4=", "action": "publish",
                                  "done_url": "javascript:alert(1)",
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        let b = WorksStore.block(from: row)
        XCTAssertEqual(b?.stage, .image)
        XCTAssertEqual(b?.action, .publish)
        XCTAssertNil(b?.image)
        XCTAssertNil(b?.safeDoneURL)
        XCTAssertEqual(b?.versions.map(\.body), ["Old", "Text"])
        let r = BlockReaction(id: "r1", blockID: "b1", workID: "w1", kind: .note, note: "Shorter", createdAt: d0, updatedAt: d0,
                              deleted: false, dirty: true)
        XCTAssertEqual(WorksStore.reaction(from: WorksStore.row(from: r, user: "user_a"))?.note, "Shorter")
    }

    func testOnlyClipsInTheOwnersFolderArePlayed() {
        let path = "00000000-0000-4000-8000-000000000001/scene-1-0a1b2c.mp4"
        var row: [String: Any] = ["id": "b1", "work_id": "w1", "stage": "video", "video": path,
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        let b = WorksStore.block(from: row)
        XCTAssertEqual(b?.stage, .video)
        XCTAssertEqual(b?.video, path)
        XCTAssertEqual(b.map { WorksStore.row(from: $0) }?["video"] as? String, path)
        for bad in ["https://example.com/a.mp4", "../secrets.mp4", path + "/../other.mp4", path.replacingOccurrences(of: ".mp4", with: ".mov")] {
            row["video"] = bad
            XCTAssertNil(WorksStore.block(from: row)?.video, bad)
        }
    }

    func testSVGCheck() {
        let ok = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 540"><rect width="10" height="10" fill="url(#g)"/></svg>"#
        XCTAssertTrue(SVGCheck.isSafe(ok))
        XCTAssertEqual(SVGCheck.aspect(ok), 960 / 540, accuracy: 0.001)
        for bad in [#"<svg onload="alert(1)"></svg>"#, #"<svg><script>x()</script></svg>"#,
                    #"<svg><image href="https://example.com/a.png"/></svg>"#, #"<svg><foreignObject/></svg>"#,
                    #"<svg><style>@import url(x)</style></svg>"#, "<div><svg></svg></div>"] {
            XCTAssertFalse(SVGCheck.isSafe(bad), bad)
        }
        let row: [String: Any] = ["id": "b2", "work_id": "w1", "svg": #"<svg onload="x()"></svg>"#,
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        XCTAssertNil(WorksStore.block(from: row)?.svg)
    }

    func testSlidesAreAllOrNone() throws {
        let one = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1080 1350"><text x="1">Four <tspan>chairs</tspan></text><text>&amp; a page</text></svg>"#
        var row: [String: Any] = ["id": "b1", "work_id": "w1", "stage": "image", "svg": one, "slides": [one, one],
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        let b = try XCTUnwrap(WorksStore.block(from: row))
        XCTAssertTrue(b.isSlideshow)
        XCTAssertEqual(b.pictures.count, 3)
        XCTAssertEqual(b.label(workKind: "card"), "Picture story")
        XCTAssertEqual(WorksStore.row(from: b)["slides"] as? [String], [one, one])
        XCTAssertEqual(SlideFile.all(of: b).map(\.number), [1, 2, 3])
        XCTAssertEqual(SVGCheck.words(one), "Four chairs & a page")
        row["clip"] = ["journal_id": "j1", "quotes": ["One two three"], "mood": "warm", "cues": ["two"]]
        let clip = try XCTUnwrap(WorksStore.block(from: row))
        XCTAssertFalse(clip.isSlideshow)
        XCTAssertEqual(clip.clip?.cues, ["two"])
        row["slides"] = [one, #"<svg onload="x()"></svg>"#]
        let unsafe = try XCTUnwrap(WorksStore.block(from: row))
        XCTAssertNil(unsafe.slides)
        XCTAssertNotNil(unsafe.svg)
    }

    func testATapOnPublishCountsForTheTextItWasMadeOn() throws {
        var row: [String: Any] = ["id": "b1", "work_id": "w1", "action": "publish", "revised_at": "2026-12-20T10:00:00Z",
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        func at(_ hour: Int) -> Date { CloudDates.parse("2026-12-20T\(hour):30:00Z")! }
        let draft = try XCTUnwrap(WorksStore.block(from: row))
        XCTAssertEqual(draft.publishState(approvedAt: nil), .draft)
        XCTAssertEqual(draft.publishState(approvedAt: at(11)), .queued)
        XCTAssertEqual(draft.publishState(approvedAt: at(10).addingTimeInterval(-3600)), .draft)
        row["done_at"] = "2026-12-20T12:00:00Z"
        let out = try XCTUnwrap(WorksStore.block(from: row))
        XCTAssertEqual(out.publishState(approvedAt: at(11)), .out)
        XCTAssertEqual(out.publishState(approvedAt: at(13)), .updating)
        row["revised_at"] = "2026-12-20T14:00:00Z"
        XCTAssertEqual(try XCTUnwrap(WorksStore.block(from: row)).publishState(approvedAt: at(11)), .improved)
    }

    @MainActor func testAClipIdeaWaitsForAnAnswer() throws {
        var row: [String: Any] = ["id": "idea", "work_id": "w-idea", "stage": "video", "action": "none",
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        let idea = try XCTUnwrap(WorksStore.block(from: row))
        XCTAssertTrue(idea.isProposal)
        let store = WorksStore()
        store.applyRemote(work: try XCTUnwrap(WorksStore.work(from: ["id": "w-idea", "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-19T10:00:00Z"])))
        store.applyRemote(block: idea)
        XCTAssertTrue(store.feed.contains { $0.id == "idea" })
        XCTAssertTrue(store.blocks(in: "w-idea").isEmpty)
        store.toggleFilm(idea)
        XCTAssertTrue(store.filmAsked("idea"))
        XCTAssertEqual(store.publishState(idea), .draft)
        store.toggleFilm(idea)
        XCTAssertFalse(store.filmAsked("idea"))
        store.toggleThumb(.down, block: idea)
        XCTAssertFalse(store.feed.contains { $0.id == "idea" })

        row["video"] = "00000000-0000-4000-8000-000000000001/idea-0a1b2c.mp4"
        XCTAssertEqual(WorksStore.block(from: row)?.isProposal, false)
        row["video"] = nil
        row["stage"] = "text"
        XCTAssertEqual(WorksStore.block(from: row)?.isProposal, false)
    }

    func testDraftsAndPublishedPieces() {
        var row: [String: Any] = ["id": "b1", "work_id": "w1", "action": "publish",
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        let draft = WorksStore.block(from: row)!
        row["commons_id"] = "four-chairs-0a1b2c"
        let inCommons = WorksStore.block(from: row)!
        row["commons_id"] = nil
        row["done_at"] = "2026-12-20T10:00:00Z"
        let onWebsite = WorksStore.block(from: row)!
        let all = [draft, inCommons, onWebsite]
        XCTAssertEqual(all.filter(PieceFilter.all.shows).count, 3)
        XCTAssertEqual(all.filter(PieceFilter.drafts.shows), [draft])
        XCTAssertEqual(all.filter(PieceFilter.published.shows), [inCommons, onWebsite])
        XCTAssertEqual(PieceFilter.drafts.count(1), "1 draft")
        XCTAssertEqual(PieceFilter.published.count(2), "2 published")
    }

    func testPublicPageHasASafeAddress() {
        XCTAssertEqual(Commons.authorPage("user-a")?.absoluteString, "https://slowclaw.social/commons/by/user-a/")
        for bad in [nil, "", "../user-a", "user-a/x", "User A"] { XCTAssertNil(Commons.authorPage(bad)) }
    }

    func testWorkCoverAndAgentRun() {
        let ok = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300"><rect width="4" height="3"/></svg>"#
        var row: [String: Any] = ["id": "w1", "title": "Script", "kind": "script", "cover": ok,
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        XCTAssertEqual(WorksStore.work(from: row)?.cover, ok)
        row["cover"] = #"<svg><image href="https://example.com/a.png"/></svg>"#
        XCTAssertNil(WorksStore.work(from: row)?.cover)

        let run = WorksStore.run(from: ["id": "r1", "started_at": "2026-12-20T10:00:00Z", "finished_at": "2026-12-20T10:20:00Z"])
        XCTAssertEqual(run?.finishedAt, CloudDates.parse("2026-12-20T10:20:00Z"))
    }
}

// MARK: - Spoken comments

final class SpokenNoteTests: XCTestCase {
    func testSpokenWordsGoAfterWhatWasTyped() {
        XCTAssertEqual(SpokenNote.adding("Make it shorter.", to: "  "), "Make it shorter.")
        XCTAssertEqual(SpokenNote.adding("Make it shorter.", to: "Good start. "), "Good start.\n\nMake it shorter.")
    }
}

// MARK: - Voice clips

final class VoiceClipTests: XCTestCase {
    /// One word every 0.4 s, with a pause of `gap` seconds before the word at `pauseAt`.
    private func spoken(_ text: String, pauseAt: Int = -1, gap: Double = 0) -> TimedTranscript {
        var t = 0.5
        let words = text.split(separator: " ").enumerated().map { i, w -> TimedTranscript.Word in
            if i == pauseAt { t += gap }
            defer { t += 0.4 }
            return .init(text: String(w), start: t, end: t + 0.3)
        }
        return TimedTranscript(text: text, words: words)
    }

    func testFindsACleanedPassage() throws {
        let t = spoken("so um yeah the garden is um a place where nobody hurries you know and that is why I go there")
        // Fillers are gone, one word is spelled differently, and there is punctuation.
        let m = try XCTUnwrap(ClipAligner.find("The garden is a place where nobody hurrys, and that is why I go there.", in: t))
        XCTAssertEqual(m.spoken.first, 3)
        XCTAssertEqual(m.spoken.last, 20)
        XCTAssertEqual(m.spoken, [3, 4, 5, 7, 8, 9, 10, 11, 14, 15, 16, 17, 18, 19, 20])
        XCTAssertEqual(m.words.first, "The")
        XCTAssertEqual(m.words.last, "there.")
        XCTAssertNil(ClipAligner.find("An entirely different sentence about trains and boats", in: t))
    }

    func testCutsFollowTheOrderAskedFor() throws {
        let t = spoken("one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen")
        let p = try ClipPlan.make(["nine ten eleven twelve thirteen", "one two three four five"], transcript: t, duration: 8)
        XCTAssertEqual(p.cuts.count, 2)
        XCTAssertGreaterThan(p.cuts[0].start, p.cuts[1].end)
        XCTAssertEqual(p.words.map(\.text).first, "nine")
        XCTAssertEqual(p.words.last?.text, "five")
        XCTAssertEqual(p.words.map(\.start), p.words.map(\.start).sorted())
        XCTAssertLessThan(try XCTUnwrap(p.words.last).start, p.length)
        XCTAssertThrowsError(try ClipPlan.make(["one two three"], transcript: t, duration: 8)) { XCTAssertEqual($0 as? ClipPlan.Problem, .tooShort) }
    }

    func testLongPausesAreShortened() throws {
        let t = spoken("one two three four five six seven eight nine ten", pauseAt: 5, gap: 3)
        // From the word timings alone, and the same when the silence is also heard.
        for quiet in [[], [ClipPlan.Cut(start: 2.4, end: 5.5)]] {
            let p = try ClipPlan.make([t.text], transcript: t, duration: 9) { ClipPlan.Loudness(start: $0.start, levels: [], quiet: quiet) }
            XCTAssertEqual(p.cuts.count, 2)
            XCTAssertEqual(p.words[5].start - p.words[4].start, 0.3 + ClipPlan.airAfter + ClipPlan.airBefore, accuracy: 0.01)
        }
        // A pause the timings hide inside a long word.
        let hidden = try ClipPlan.make(["one two three four five six seven eight nine ten"], transcript: spoken(t.text), duration: 5) {
            ClipPlan.Loudness(start: $0.start, levels: [], quiet: [ClipPlan.Cut(start: 2, end: 3)])
        }
        XCTAssertEqual(hidden.length, 3.9 + 0.45 - 1 + ClipPlan.airAfter + ClipPlan.airBefore, accuracy: 0.02)
    }

    func testStumblesAndRepeatsAreCutOut() throws {
        let t = spoken("so I was thinking every tool has pros and cons every tool has pros and cons um and yeah so it feels like we have forgotten that a tool is just a tool")
        let p = try ClipPlan.make(["Every tool has pros and cons. We have forgotten that a tool is just a tool."], transcript: t, duration: 14)
        // Said twice: the second take is the one heard.
        XCTAssertEqual(p.cuts.count, 2)
        XCTAssertGreaterThan(p.cuts[0].start, t.words[9].end)
        XCTAssertLessThan(p.cuts[0].end, t.words[16].start)
        XCTAssertGreaterThan(p.cuts[1].start, t.words[21].end)
        XCTAssertEqual(p.words.count, 16)
        XCTAssertEqual(p.length, 16 * 0.4, accuracy: 0.6)
        // One word taken out of the middle of a sentence.
        let one = try ClipPlan.make(["it feels like we forgotten that a tool is just a tool"], transcript: t, duration: 14)
        XCTAssertEqual(one.cuts.count, 2)
    }

    func testTheLastWordIsHeardToItsEnd() throws {
        let t = spoken("one two three four five six seven eight nine ten eleven"), end = t.words[9].end
        // The tenth word sounds on for 60 ms after the end that the transcript gives.
        let p = try ClipPlan.make(["one two three four five six seven eight nine ten"], transcript: t, duration: 9) { part in
            let levels = (0..<Int(part.length / 0.01)).map { abs(part.start + (Double($0) + 0.5) * 0.01 - (end + 0.1)) < 0.011 ? Float(0.001) : 0.2 }
            return ClipPlan.Loudness(start: part.start, levels: levels, quiet: [])
        }
        XCTAssertEqual(try XCTUnwrap(p.cuts.last).end, end + 0.1, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(p.cuts.first).start, 0.35, accuracy: 0.11)
    }

    /// A real line of the computer voice (Kokoro), as the server sends it: read to its last word.
    func testASpokenLineIsReadWhole() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "spoken-line", withExtension: "mp3"))
        // What a single read brings, for the log: it is why `channels` reads on until the end.
        let file = try AVAudioFile(forReading: url)
        let once = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: once, frameCount: AVAudioFrameCount(file.length))
        print("spoken-line: one read brings \(once.frameLength) of \(file.length) frames")
        let all = try ClipAudio.read(url)
        XCTAssertEqual(Double(all.count) / ClipAudio.rate, 3.46, accuracy: 0.1)
        XCTAssertEqual(Double(ClipAudio.trim(all).count) / ClipAudio.rate, 3.12, accuracy: 0.1)
        XCTAssertEqual(Double(try ClipAudio.read(url, from: 1, to: 2).count) / ClipAudio.rate, 1, accuracy: 0.05)
    }

    func testWordsStayAwayFromTheEdges() throws {
        for line in ["MOMENTUM MAKES A MAN", "What makes women warm", "one", "Whom would we welcome"] {
            let size = OpenCard.fitting([line], size: 96)
            let font = try XCTUnwrap(UIFont(name: "Georgia", size: CGFloat(size)))
            XCTAssertLessThanOrEqual((line as NSString).size(withAttributes: [.font: font]).width, OpenCard.widest + 1, line)
        }
        XCTAssertEqual(OpenCard.fitting(["one"], size: 96), 96)
        let room = ClipPicture.size.width - 2 * ClipPicture.edge, long = "Boundaries are useful lines and not walls between us"
        XCTAssertLessThanOrEqual((long as NSString).size(withAttributes: [.font: ClipPicture.titleFont(long)]).width, room)
        XCTAssertEqual(ClipPicture.titleFont("Benches").pointSize, 40)
        XCTAssertTrue(ClipPicture.alone.minX >= 60 && ClipPicture.alone.maxX <= 1020)
    }

    func testCutsFallInTheQuietestMoment() {
        var levels = [Float](repeating: 0.2, count: 100)
        levels[53] = 0.01
        let sound = ClipPlan.Loudness(start: 10, levels: levels, quiet: [])
        XCTAssertEqual(sound.quietest(near: 10.5), 10.535, accuracy: 0.001)
        XCTAssertEqual(sound.quietest(near: 10.2), 10.2)
        XCTAssertEqual(sound.quietest(near: 40), 40)
    }

    func testHearsSilenceInTheOpenAir() {
        // Speech over steady noise at an eighth of its level, with a pause of one second.
        let x = (0..<Int(3 * ClipAudio.rate)).map { i -> Float in
            let s = Double(i) / ClipAudio.rate, noise = 0.0125 * sin(2 * .pi * 900 * s)
            return Float(noise + ((1..<2).contains(s) ? 0 : 0.1 * sin(2 * .pi * 200 * s)))
        }
        let quiet = ClipAudio.loudness(x, offset: 5).quiet
        XCTAssertEqual(quiet.count, 1)
        XCTAssertEqual(quiet.first?.start ?? 0, 6, accuracy: 0.03)
        XCTAssertEqual(quiet.first?.end ?? 0, 7, accuracy: 0.03)
    }

    func testPagesKeepEveryWord() {
        let words = "A first short sentence is here. Then comes a much longer one, which goes on for a while, and it needs more than one page to be read in comfort by anybody. The end."
            .split(separator: " ").enumerated().map { ClipPlan.Word(text: String($1), start: Double($0)) }
        let pages = ClipPlan.pages(words)
        XCTAssertEqual(pages.flatMap { $0 }, words)
        XCTAssertEqual(pages.first?.last?.text, "here.")
        XCTAssertTrue(pages.allSatisfy { $0.reduce(0) { $0 + $1.text.count + 1 } <= 91 })
    }

    func testPicturesTurnWithTheWords() {
        let words = "Stay a while, and stay long. Then go home.".split(separator: " ").enumerated().map { ClipPlan.Word(text: String($1), start: Double($0) + 1) }
        // "stay" is looked for after the picture before it.
        XCTAssertEqual(ClipPlan.turns(words, cues: ["and stay", "Then go"], count: 3), [0, 3.9, 6.9])
        XCTAssertEqual(ClipPlan.turns(words, cues: ["not said", "then go"], count: 3), [0, 3.45, 6.9])
        XCTAssertEqual(ClipPlan.turns(words, cues: [], count: 1), [0])
        let spread = ClipPlan.turns(words, cues: [], count: 4)
        XCTAssertEqual(spread, spread.sorted())
        XCTAssertEqual(Set(spread).count, 4)
    }

    func testAClipShowsItsPictures() throws {
        func plain(_ color: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 108, height: 135)).image { color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 108, height: 135)) }
        }
        let words = ["One", "two", "three", "four"].enumerated().map { ClipPlan.Word(text: $1, start: Double($0) + 1) }
        let picture = try XCTUnwrap(ClipPicture(title: "Counting", words: words, voice: [Float](repeating: 0.1, count: 48_000 * 5), length: 6, mood: .calm,
                                                slides: ClipSlides(images: [plain(.red), plain(.blue)], cues: ["three"])))
        func middle(at time: Double) throws -> [UInt8] {
            let w = Int(ClipPicture.size.width), h = Int(ClipPicture.size.height)
            let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            picture.draw(at: time, in: context)
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self), at = (770 * w + 540) * 4
            return [data[at], data[at + 1], data[at + 2]]
        }
        let first = try middle(at: 1), second = try middle(at: 4)
        XCTAssertGreaterThan(first[0], 200); XCTAssertLessThan(first[2], 60)
        XCTAssertGreaterThan(second[2], 200); XCTAssertLessThan(second[0], 60)
    }

    /// From a real clip: "cannot move." was missing on the screen, because the third line did not count.
    func testEveryLineOfAPageIsShown() throws {
        let said = "A lid sits stuck on a jar, and everyone there explains why it cannot move."
        let words = said.split(separator: " ").enumerated().map { ClipPlan.Word(text: String($1), start: Double($0) * 0.1) }
        XCTAssertEqual(ClipPlan.pages(words).count, 1)
        let ground = UIGraphicsImageRenderer(size: CGSize(width: 108, height: 135)).image { UIColor.black.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 108, height: 135)) }
        let picture = try XCTUnwrap(ClipPicture(title: "Lid", words: words, voice: [Float](repeating: 0.1, count: 48_000 * 5), length: 6, mood: .calm,
                                                slides: ClipSlides(images: [ground], cues: [])))
        let canvas = try XCTUnwrap(ClipPicture.canvas(scale: 1))
        picture.draw(at: 4, in: canvas)
        let data = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
        // Rows with white letters, counted as lines of text between the picture and the sound wave.
        var lines = 0, inside = false
        for y in 1375..<1692 {
            let row = y * canvas.bytesPerRow
            let white = (0..<canvas.width).filter { x in (0..<3).allSatisfy { data[row + x * 4 + $0] > 245 } }.count > 3
            if white, !inside { lines += 1 }
            inside = white
        }
        XCTAssertEqual(lines, 3)
    }

    /// Frames are only drawn again when something in them moved.
    func testAFrameIsDrawnAgainOnlyWhenItChanged() throws {
        let words = ["One", "two", "three", "four"].enumerated().map { ClipPlan.Word(text: $1, start: Double($0) + 1) }
        let score = ClipScore(title: "Counting", words: words, bars: ClipScore.bars([Float](repeating: 0.1, count: 48_000 * 6)), length: 6, mood: .calm)
        let picture = try XCTUnwrap(ClipPicture(score, scale: 0.25))
        let moments = (0..<180).map { picture.moment(at: Double($0) / 30) }
        let drawn = 1 + zip(moments, moments.dropFirst()).filter { $0 != $1 }.count
        XCTAssertGreaterThan(drawn, 50)
        XCTAssertLessThan(drawn, 130)
        XCTAssertNotEqual(picture.moment(at: 1.95), picture.moment(at: 2.0))

        // A frame shows the same whether it is drawn alone or after others.
        func pixels(_ picture: ClipPicture, _ time: Double) throws -> [UInt8] {
            let canvas = try XCTUnwrap(ClipPicture.canvas(scale: 0.25))
            picture.draw(at: time, in: canvas)
            let data = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: data, count: canvas.bytesPerRow * canvas.height))
        }
        for time in [0.2, 1.4, 3.3] { _ = try pixels(picture, time) }
        XCTAssertEqual(try pixels(picture, 2.5), try pixels(try XCTUnwrap(ClipPicture(score, scale: 0.25)), 2.5))
    }

    func testClipRows() {
        var row: [String: Any] = ["id": "b1", "work_id": "voice-clips", "stage": "video", "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z",
                                  "clip": ["journal_id": "j1", "quotes": ["One two three"], "mood": "warm"]]
        let b = WorksStore.block(from: row)
        XCTAssertEqual(b?.clip, ClipSpec(journalID: "j1", quotes: ["One two three"], mood: .warm))
        XCTAssertEqual(b.flatMap { ClipSpec(row: WorksStore.row(from: $0)["clip"]) }, b?.clip)
        row["clip"] = ["journal_id": "j1", "quotes": [String]()]
        XCTAssertNotNil(WorksStore.block(from: row))
        XCTAssertNil(WorksStore.block(from: row)?.clip)
        XCTAssertEqual(VoiceClipStore.fileName("What is a day/for? "), "What is a dayfor")
        XCTAssertEqual(VoiceClipStore.fileName("?!"), "Voice clip")
    }

    @MainActor
    func testAClipCountsAsPublishedOnlyOnceUploaded() {
        var row: [String: Any] = ["id": "b1", "work_id": "voice-clips", "stage": "video", "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        XCTAssertEqual(WorksStore.block(from: row).map(VoiceClipStore.shared.isUploaded), true)
        row["clip"] = ["journal_id": "j1", "quotes": ["One two three"], "mood": "warm"]
        XCTAssertEqual(WorksStore.block(from: row).map(VoiceClipStore.shared.isUploaded), false)
        row["video"] = "00000000-0000-4000-8000-000000000001/b1-0a1b2c.mp4"
        XCTAssertEqual(WorksStore.block(from: row).map(VoiceClipStore.shared.isUploaded), true)
    }

    func testTheLongestClipCanStillBeUploaded() {
        for length in [5.0, 30, 60, 102.5] {
            // Pictures may run a fifth over their target; sound is 160 kbit/s.
            let bytes = (Double(ClipRenderer.bitRate(length: length)) * 1.2 + 160_000) * length / 8
            XCTAssertLessThan(bytes, 50_000_000)
        }
    }

    func testMusicLoopsWithoutAStepAndIsBundled() throws {
        for mood in ClipMood.allCases where mood != .none {
            let music = try XCTUnwrap(ClipAudio.music(mood), mood.rawValue)
            XCTAssertEqual(music.count, 2)
            XCTAssertGreaterThan(music[0].count, 30 * 48_000)
        }
        let long = ClipAudio.loop([Float](repeating: 0.5, count: 5 * 48_000), length: 11 * 48_000)
        XCTAssertEqual(long.count, 11 * 48_000)
        XCTAssertTrue(long.allSatisfy { abs($0 - 0.5) < 0.001 })
    }

    /// The whole way: a recording with a long silence becomes a video with sound, a sound file and a still.
    func testRendersAClip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let t = spoken("one two three four five six seven eight nine ten", pauseAt: 5, gap: 3)
        let rate = 24_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(9 * rate)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<Int(buffer.frameLength) {
            let s = Double(i) / rate
            samples[i] = t.words.contains { s >= $0.start && s < $0.end } ? Float(0.05 * sin(2 * .pi * 220 * s)) : 0
        }
        let recording = folder.appendingPathComponent("recording.caf")
        try AVAudioFile(forWriting: recording, settings: format.settings).write(from: buffer)

        let spec = ClipSpec(journalID: "j1", quotes: [t.text], mood: .calm)
        var clock = Date()
        func took(_ what: String) { print("TIMING", what, String(format: "%.2f s", Date().timeIntervalSince(clock))); clock = Date() }
        let cut = folder.appendingPathComponent("sound.m4a")
        let score = try ClipRenderer.compose(spec, title: "Counting", recording: recording, transcript: t, sound: cut)
        took("until the clip can be played")
        // What is played before the video is there lasts as long as the video.
        XCTAssertEqual(try ClipAudio.read(cut).count, Int(score.length * ClipAudio.rate), accuracy: 4800)
        XCTAssertNotNil(score.still(scale: ClipPicture.screenScale))
        took("still")
        let files = try await ClipRenderer.film(score, sound: cut, folder: folder, name: "Counting")
        took("video of \(score.length) s")
        let video = AVURLAsset(url: files.video)
        let pictures = try await video.loadTracks(withMediaType: .video), sound = try await video.loadTracks(withMediaType: .audio)
        XCTAssertEqual(pictures.count, 1)
        XCTAssertEqual(sound.count, 1)
        let size = try await pictures[0].load(.naturalSize)
        XCTAssertEqual(size, ClipPicture.size)
        // Ten words with the silence shortened, air at both ends, and the music before and after.
        let expected = 3.8 + ClipPlan.airAfter + ClipPlan.airBefore + 0.5 + ClipAudio.intro + ClipAudio.outro
        let length = try await video.load(.duration).seconds, heard = try await sound[0].load(.timeRange).duration.seconds
        XCTAssertEqual(length, expected, accuracy: 0.5)
        XCTAssertEqual(heard, length, accuracy: 0.2)
        XCTAssertNotNil(UIImage(contentsOfFile: files.still.path))
        // The quiet recording was brought up to a normal level.
        let heardFile = folder.appendingPathComponent("heard.m4a")
        let export = try XCTUnwrap(AVAssetExportSession(asset: video, presetName: AVAssetExportPresetAppleM4A))
        try await export.export(to: heardFile, as: .m4a)
        let mixed = try ClipAudio.read(heardFile)
        XCTAssertGreaterThan(ClipAudio.speechLevel(ClipAudio.levels(mixed)), 0.1)
        XCTAssertLessThanOrEqual(mixed.map(abs).max() ?? 1, 1)
    }
}

// MARK: - Open model

final class OpenModelTests: XCTestCase {
    func testWhatTheOpenModelDoesNotMake() {
        // The rules reach every request that writes or draws.
        for k in OpenKind.allCases { XCTAssertTrue(OpenPrompt.write(k).contains(OpenSafety.limits)) }
        XCTAssertTrue(OpenPrompt.decide(OpenKind.allCases).contains(OpenSafety.limits))
        for rules in [OpenDraw.scene, OpenDraw.card, OpenStory.drawing] { XCTAssertTrue(rules.contains(OpenSafety.drawing)) }
        XCTAssertEqual(OpenSafety.declined("```json\n{\"make\": [], \"blocked\": \"sexual\"}\n```"), "sexual")
        XCTAssertEqual(OpenSafety.declined("{\"blocked\": \"no idea\"}"), "other")
        XCTAssertNil(OpenSafety.declined("{\"make\": []}"))
        XCTAssertNil(OpenSafety.declined("{\"title\": \"A bench\", \"body\": \"blocked\"}"))
        XCTAssertEqual(OpenSafety.verdict("{\"blocked\": []}", count: 2), [:])
        XCTAssertEqual(OpenSafety.verdict("{\"blocked\": [{\"n\": 2, \"reason\": \"hate\"}]}", count: 2), [1: "hate"])
        // Unclear answers never let anything through.
        XCTAssertNil(OpenSafety.verdict("Looks fine to me.", count: 1))
        XCTAssertNil(OpenSafety.verdict("{\"blocked\": \"none\"}", count: 1))
        XCTAssertEqual(OpenSafety.verdict("{\"blocked\": [{\"n\": 9, \"reason\": \"hate\"}]}", count: 2), [0: "other", 1: "other"])
        XCTAssertTrue(OpenSafety.Refused(reason: "self-harm").offersHelp)
        // What a picture is drawn from is read, too.
        let story = OpenPrompt.Draft(title: "T", body: "B", mood: .calm, quotes: [], plan: .init(world: "W", scenes: ["S"]))
        XCTAssertEqual(story.checked, "T\n\nB\n\nW\n\nS")
    }

    func testDecisionIsReadStrictly() throws {
        XCTAssertEqual(OpenPrompt.plans("```json\n{\"make\": []}\n```", allowed: OpenKind.allCases), [])
        XCTAssertNil(OpenPrompt.plans("Nothing here.", allowed: OpenKind.allCases))
        let answer = #"{"make":[{"form":"card","point":"a"},{"form":"card","point":"b"},{"form":"film","point":"c"},{"form":"clip","point":"d"}]}"#
        XCTAssertEqual(OpenPrompt.plans(answer, allowed: [.card, .post]), [.init(kind: .card, point: "a")])
        // What needs its situation is no quote card.
        let bound = #"{"make": [{"form": "card", "point": "a", "about": "opening a repair café"}]}"#
        XCTAssertEqual(OpenPrompt.plans(bound, allowed: [.card, .post]), [.init(kind: .post, point: "a", about: "opening a repair café")])
        XCTAssertEqual(OpenPrompt.plans(bound, allowed: [.card]), [])
        XCTAssertTrue(OpenPrompt.Plan(kind: .post, point: "a", about: "a repair café").wish.contains("a repair café"))
        let card = try XCTUnwrap(OpenCard.svg("Nobody is lost who is in no hurry", about: "On <slow> walks", mood: .calm, seed: "seed"))
        XCTAssertTrue(card.contains("On &lt;slow&gt; walks") && SVGCheck.isSafe(card))
    }

    /// An entry is read against what was there before it, and a piece says what it adds to which of it.
    func testAPieceMovesSomethingForward() throws {
        let going = OpenGoing(items: [
            .init(kind: .idea, id: "i", title: "Neighbourhood store", summary: "A shop at cost.", held: "People join quickly.", parts: ["2026-12-27: Space is the hard part."]),
            .init(kind: .idea, id: "n", title: "Empty hours", summary: "Hours nobody uses.", isNew: true),
            .init(kind: .book, id: "b", title: "Zero Profit", summary: "How a shop opens.", parts: ["Seven signatures"], gaps: "Where the first room is."),
        ])
        XCTAssertTrue(going.text.contains("1 | idea | Neighbourhood store") && going.text.contains("3 | book | Zero Profit") && going.text.contains("Still missing: Where the first room is."))
        XCTAssertFalse(going.text.contains("Hours nobody uses."), "What the entry itself has just opened would look known")
        let answer = #"{"make": [{"form": "post", "point": "a", "about": "a store", "moves": 3, "adds": "hours instead of a room.", "missing": "Cold storage."}, {"form": "piece", "point": "b", "moves": 9, "adds": "x", "missing": "y"}]}"#
        let plans = try XCTUnwrap(OpenPrompt.plans(answer, allowed: OpenKind.allCases, going: going.items.count))
        XCTAssertEqual(plans, [.init(kind: .post, point: "a", about: "a store", moves: 2, adds: "hours instead of a room", missing: "Cold storage."), .init(kind: .piece, point: "b")])
        XCTAssertTrue(going.wish(plans[0]).contains("the book \"Zero Profit\" and adds: hours instead of a room."))
        XCTAssertTrue(going.known(plans[0]).contains("How a shop opens."))
        XCTAssertEqual(going.wish(plans[1]) + going.known(plans[1]), "")
        // A line for a card has to stay one.
        let long = #"{"make": [{"form": "post", "point": "a", "moves": 1, "adds": "\#(String(repeating: "word ", count: 20))"}]}"#
        XCTAssertEqual(OpenPrompt.plans(long, allowed: [.post], going: 3)?.first?.adds, "")
        // Turned into a post, a card keeps its place.
        let card = #"{"make": [{"form": "card", "point": "a", "about": "a store", "moves": 1, "adds": "who waters first"}]}"#
        XCTAssertEqual(OpenPrompt.plans(card, allowed: [.card, .post], going: 3), [.init(kind: .post, point: "a", about: "a store", moves: 0, adds: "who waters first")])
        XCTAssertTrue(OpenGoing(items: []).text.contains("Nothing yet"))
    }

    func testTheEditorIsReadStrictly() {
        XCTAssertEqual(OpenEditor.verdict(#"{"left": "a radio", "verdict": "keep", "note": ""}"#), .keep)
        XCTAssertEqual(OpenEditor.verdict(#"{"left": "a radio", "verdict": "rewrite", "note": "Cut the last line."}"#), .rewrite("Cut the last line."))
        XCTAssertEqual(OpenEditor.verdict(#"{"verdict": "rewrite"}"#), .drop, "Nothing to go by")
        XCTAssertEqual(OpenEditor.verdict(#"{"left": "", "verdict": "drop"}"#), .drop)
        XCTAssertNil(OpenEditor.verdict("Lovely."))
        let d = OpenPrompt.Draft(title: "T", body: "B", mood: .calm, quotes: [])
        for kind in OpenKind.allCases { XCTAssertTrue(OpenEditor.material(d, kind, said: "said").contains("said")) }
        XCTAssertEqual(OpenPrompt.most(from: "A short entry"), 2)
        XCTAssertEqual(OpenPrompt.most(from: String(repeating: "word ", count: 700)), 3)
    }

    func testClipQuotesMustBeInTheEntry() {
        let entry = "A bench is a place\nto wait for nothing. That is its whole point."
        let good = #"{"title":"On benches","quotes":["A bench is a place to wait for nothing."],"mood":"calm"}"#
        XCTAssertEqual(OpenPrompt.draft(good, kind: .clip, entry: entry)?.quotes, ["A bench is a place to wait for nothing."])
        // Words may be left out, but not moved or replaced.
        let cut = #"{"title":"On benches","quotes":["A bench is a place to wait."],"mood":"calm"}"#
        XCTAssertNotNil(OpenPrompt.draft(cut, kind: .clip, entry: entry))
        let moved = #"{"title":"On benches","quotes":["To wait is a bench."],"mood":"calm"}"#
        XCTAssertNil(OpenPrompt.draft(moved, kind: .clip, entry: entry))
        let changed = #"{"title":"On benches","quotes":["A bench is a spot to wait for nothing."],"mood":"calm"}"#
        XCTAssertNil(OpenPrompt.draft(changed, kind: .clip, entry: entry))
    }

    func testCardFitsAndIsSafe() throws {
        let words = "A bench is the only machine that works <best> when nobody & nothing uses it for anything"
        let lines = try XCTUnwrap(OpenCard.lines(words))
        XCTAssertEqual(lines.joined(separator: " "), words)
        XCTAssertLessThanOrEqual(lines.count, 6)
        for mood in ClipMood.allCases {
            let svg = try XCTUnwrap(OpenCard.svg(words, mood: mood, seed: "seed"))
            XCTAssertTrue(SVGCheck.isSafe(svg))
            XCTAssertNotNil(XMLParser(data: Data(svg.utf8)).parse() ? svg : nil)
            XCTAssertEqual(SVGCheck.aspect(svg), 0.8, accuracy: 0.001)
        }
        XCTAssertNil(OpenCard.lines(String(repeating: "longerwords ", count: 40)))
    }

    func testOpenTitle() {
        XCTAssertEqual(OpenTitle.clean("“Moving the bench outside.”\n"), "Moving the bench outside")
        XCTAssertEqual(OpenTitle.clean("Title: Why I walk"), "Why I walk")
        XCTAssertEqual(OpenTitle.clean("What now?"), "What now?")
        XCTAssertNil(OpenTitle.clean("Here is a title:\nWhy I walk"))
        XCTAssertNil(OpenTitle.clean("  \n"))
        XCTAssertNil(OpenTitle.clean(String(repeating: "word ", count: 13)))

        let start = Date(timeIntervalSince1970: 1_000)
        var j = Journal(id: "a", title: "", body: String(repeating: "word ", count: 12), transcript: "word", audioPath: "a.m4a", createdAt: start,
                        updatedAt: start, status: .ready, organized: true, deleted: false, dirty: false)
        XCTAssertTrue(OpenTitle.wanted(j, since: start))
        XCTAssertFalse(OpenTitle.wanted(j, since: start.addingTimeInterval(1)))
        j.transcript = nil
        XCTAssertFalse(OpenTitle.wanted(j, since: start), "Only the app's note that nothing was heard")
        j.audioPath = nil
        XCTAssertTrue(OpenTitle.wanted(j, since: start), "Typed")
        j.organized = false
        XCTAssertFalse(OpenTitle.wanted(j, since: start), "The phone tries first")
        j.organized = true
        j.title = "Mine"
        XCTAssertFalse(OpenTitle.wanted(j, since: start))
        j.title = ""
        j.body = "Buy milk"
        XCTAssertFalse(OpenTitle.wanted(j, since: start))
    }

    func testImportedRecordingsAreReadHoweverOldTheyAre() {
        let start = Date(), old = start.addingTimeInterval(-200 * 86_400)
        var j = Journal(id: "a", title: "", body: String(repeating: "word ", count: 30), transcript: "word", audioPath: "Recordings/import_1.m4a", createdAt: old,
                        updatedAt: old, status: .ready, organized: true, deleted: false, dirty: false)
        XCTAssertTrue(j.isImported && j.isOld())
        XCTAssertTrue(OpenWriter.shouldRead(j, since: start, length: nil))
        XCTAssertFalse(OpenWriter.shouldRead(j, since: start, length: nil, linked: true), "Used before the Feed began")
        XCTAssertFalse(OpenWriter.shouldRead(j, since: start, length: j.body.count), "Read once")
        XCTAssertTrue(OpenTitle.wanted(j, since: start))
        XCTAssertFalse(OpenTodos.wanted(j, since: start, now: start, length: nil), "Its to-dos are out of date")
        j.audioPath = "Recordings/recording_1.m4a"
        XCTAssertFalse(j.isImported)
        XCTAssertFalse(OpenWriter.shouldRead(j, since: start, length: nil))
        XCTAssertFalse(OpenTitle.wanted(j, since: start))
    }

    func testLookingBackKeepsItsPace() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        XCTAssertTrue(OpenQuiet.isDue(now: now, looked: nil, tried: nil, entry: nil, made: []))
        XCTAssertFalse(OpenQuiet.isDue(now: now, looked: ago(2), tried: ago(2), entry: nil, made: []))
        XCTAssertTrue(OpenQuiet.isDue(now: now, looked: ago(4), tried: ago(4), entry: ago(5), made: [ago(4), ago(9)]))
        XCTAssertFalse(OpenQuiet.isDue(now: now, looked: ago(4), tried: ago(4), entry: ago(1), made: []), "An entry has just moved the Feed")
        XCTAssertFalse(OpenQuiet.isDue(now: now, looked: ago(9), tried: ago(0.2), entry: nil, made: []), "A failed look waits a little")
        XCTAssertFalse(OpenQuiet.isDue(now: now, looked: ago(4), tried: ago(4), entry: nil, made: [ago(4), ago(9), ago(20)]))
        XCTAssertTrue(OpenQuiet.isDue(now: now, looked: ago(4), tried: ago(4), entry: nil, made: [ago(4), ago(9), ago(25)]))

        let ideas = [OpenQuiet.Idea(id: "small", entries: 1, newest: ago(900)), .init(id: "big", entries: 9, newest: ago(900)), .init(id: "empty", entries: 0, newest: .distantPast),
                     .init(id: "quiet", entries: 3, newest: ago(900)), .init(id: "moved", entries: 3, newest: ago(30))]
        XCTAssertEqual(OpenQuiet.turn(ideas, looked: ["quiet": ago(100), "moved": ago(100)], now: now), ["big", "small", "moved"])
        XCTAssertEqual(OpenQuiet.turn(ideas, looked: ["quiet": ago(200), "moved": ago(100), "big": ago(1), "small": ago(1)], now: now), ["quiet", "moved"])
        XCTAssertEqual(OpenQuiet.spread([1, 2, 3, 4, 5], 3), [1, 3, 5])
        XCTAssertEqual(OpenQuiet.spread([1, 2], 3), [1, 2])
        XCTAssertEqual(OpenQuiet.spread([Int](), 2), [])
    }

    func testLookingBackReadsTheAnswer() {
        func choice(_ s: String, ask: Bool = true) -> OpenQuiet.Choice? { OpenQuiet.choice(s, kinds: [.card, .post], entries: 4, pieces: 1, ask: ask) }
        XCTAssertEqual(choice(#"{"do": "nothing"}"#), .nothing)
        XCTAssertNil(choice("Nothing today."))
        XCTAssertEqual(choice(#"{"do": "make", "form": "card", "point": "Benches wait", "entries": [4, 1, 4, 9]}"#), .make(.init(kind: .card, point: "Benches wait"), entries: [3, 0]))
        XCTAssertEqual(choice(#"{"do": "make", "form": "card", "point": "Benches wait", "entries": []}"#), .nothing, "It must stand on something the person said")
        XCTAssertEqual(choice(#"{"do": "make", "form": "piece", "point": "Benches wait", "entries": [1]}"#), .nothing, "Not offered today")
        XCTAssertEqual(choice(#"{"do": "improve", "piece": 1, "point": "Benches talk", "entries": [2]}"#), .improve(piece: 0, point: "Benches talk", entries: [1]))
        XCTAssertEqual(choice(#"{"do": "improve", "piece": 2, "point": "Benches talk"}"#), .nothing)
        XCTAssertEqual(choice(#"{"do": "ask", "question": "Who sits there in winter?"}"#), .ask("Who sits there in winter?"))
        XCTAssertEqual(choice(#"{"do": "ask", "question": "Who sits there in winter?"}"#, ask: false), .nothing)
        let rules = OpenQuiet.rules([.card], improve: false, ask: true)
        XCTAssertTrue(rules.contains("card, in their words: one line") && rules.contains(#""do": "ask""#) && rules.contains(OpenSafety.limits))
        XCTAssertFalse(rules.contains("improve") || rules.contains("piece, a passage"))
    }

    func testOpenTodos() {
        XCTAssertEqual(OpenTodos.answer(#"{"todos": ["call the bank on Thursday.", "Call the bank on  Thursday", "", "Buy filters"]}"#), ["Call the bank on Thursday", "Buy filters"])
        XCTAssertEqual(OpenTodos.answer(#"{"todos": []}"#), [])
        XCTAssertNil(OpenTodos.answer("There are none."))

        let now = Date(timeIntervalSince1970: 1_800_000_000), start = now.addingTimeInterval(-86_400)
        var j = Journal(id: "a", title: "", body: "Call the bank tomorrow", transcript: nil, audioPath: nil, createdAt: start,
                        updatedAt: start, status: .ready, organized: true, deleted: false, dirty: false)
        XCTAssertTrue(OpenTodos.wanted(j, since: start, now: now, length: nil))
        XCTAssertFalse(OpenTodos.wanted(j, since: now, now: now, length: nil))
        XCTAssertFalse(OpenTodos.wanted(j, since: start, now: now.addingTimeInterval(14 * 86_400), length: nil), "Out of date")
        XCTAssertFalse(OpenTodos.wanted(j, since: start, now: now, length: j.body.count))
        j.body += String(repeating: " and more", count: 6)
        XCTAssertTrue(OpenTodos.wanted(j, since: start, now: now, length: 22), "It grew")
        j.organized = false
        XCTAssertFalse(OpenTodos.wanted(j, since: start, now: now, length: nil))

        func todo(_ text: String, _ journal: String?, done: Bool = false, deleted: Bool = false) -> SpaceItem {
            SpaceItem(id: text, spaceID: "", journalID: journal, kind: .todo, text: text, done: done, createdAt: now, updatedAt: now, deleted: deleted, dirty: false)
        }
        let known = OpenTodos.known([todo("Here, removed", "a", deleted: true), todo("Elsewhere, open", "b"), todo("Elsewhere, done", "b", done: true)], journal: "a")
        XCTAssertTrue(known.contains("- Here, removed") && known.contains("- Elsewhere, open"))
        XCTAssertFalse(known.contains("Elsewhere, done"))
        XCTAssertEqual(OpenTodos.known([], journal: "a"), "")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertTrue(OpenTodos.day(Date(timeIntervalSince1970: 0), calendar: utc).hasPrefix("The entry is from Thursday, 1 January 1970. The day after is Friday, 2 January 1970."))
    }

    func testPictureStory() throws {
        func answer(_ n: Int, _ words: String = "A bench waits <for> nobody") -> String {
            let slides = (0..<n).map { _ in ["words": words, "picture": "A bench"] }
            let v: [String: Any] = ["title": "Benches", "world": "A park", "slides": slides, "mood": "warm"]
            return String(decoding: try! JSONSerialization.data(withJSONObject: v), as: UTF8.self)
        }
        XCTAssertNil(OpenPrompt.draft(answer(3), kind: .story, entry: ""))
        XCTAssertNil(OpenPrompt.draft(answer(7), kind: .story, entry: ""))
        XCTAssertNil(OpenPrompt.draft(answer(4, String(repeating: "many words ", count: 20)), kind: .story, entry: ""))
        let d = try XCTUnwrap(OpenPrompt.draft(answer(4), kind: .story, entry: "")), plan = try XCTUnwrap(d.plan)
        XCTAssertEqual(d.body.components(separatedBy: "\n\n").count, 4)

        var s = OpenStory(id: "open:s", workID: OpenKind.story.workID, idea: nil, journalID: "j", title: d.title, words: d.quotes, mood: d.mood, world: plan.world, scenes: plan.scenes)
        XCTAssertFalse(s.request.contains("<before>"))
        let ground = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1080 1350\"><rect width=\"9\" height=\"9\"/><circle r=\"4\"/><path d=\"M0 0H9V9Z\"/></svg>"
        s.take(ground)
        XCTAssertTrue(s.request.contains("<before>") && s.request.hasSuffix("Draw picture 2 of 4."))
        XCTAssertNil(s.pictures)
        // Three bad answers leave a plain ground, and the story goes on.
        for _ in 0..<3 { s.take("no") }
        XCTAssertEqual(s.drawn, [ground, ""])
        s.take(ground); s.take(ground)
        let all = try XCTUnwrap(s.pictures)
        XCTAssertEqual(all.count, 4)
        for svg in all { XCTAssertTrue(SVGCheck.isSafe(svg) && XMLParser(data: Data(svg.utf8)).parse()) }
        XCTAssertEqual(SVGCheck.words(all[1]), "A bench waits <for> nobody")
        XCTAssertTrue(all[3].contains("SlowClaw"))
    }

    func testOnlyPlainDrawingsAreUsed() throws {
        let shapes = ##"<rect width="1080" height="1350" fill="#123"/><circle cx="9" cy="9" r="4"/><path d="M0 0H9V9Z"/>"##
        func svg(_ inside: String, _ box: String = "0 0 1080 1350") -> String { "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(box)\">\(inside)</svg>" }
        let good = try XCTUnwrap(OpenDraw.svg("Here it is:\n```svg\n" + svg(shapes) + "\n```", kind: .card))
        XCTAssertNil(OpenDraw.svg(svg(shapes), kind: .piece))
        XCTAssertNotNil(OpenDraw.svg(svg(shapes, "0 0 960 540"), kind: .piece))
        XCTAssertNil(OpenDraw.svg(svg(shapes + "<text>no</text>"), kind: .card))
        XCTAssertNil(OpenDraw.svg(svg(shapes + "<image href=\"x\"/>"), kind: .card))
        XCTAssertNil(OpenDraw.svg(svg(shapes + "<g>"), kind: .card))
        XCTAssertNil(OpenDraw.svg("I cannot draw that.", kind: .card))
        let card = try XCTUnwrap(OpenCard.svg("A bench waits <for> nobody", on: good))
        XCTAssertTrue(SVGCheck.isSafe(card) && XMLParser(data: Data(card.utf8)).parse())
        XCTAssertTrue(card.contains("&lt;for&gt;"))
    }

    // MARK: - Painted pictures and thoughts told back

    func testStoriesKeepComing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ days: Double, painted: Bool = true) -> (at: Date, painted: Bool) { (now.addingTimeInterval(-days * 86_400), painted) }
        let drawn = [ago(0.1, painted: false), ago(3, painted: false), ago(4, painted: false), ago(5, painted: false)]
        XCTAssertTrue(OpenKind.story.hasRoom(after: drawn, paints: true, now: now), "drawn stories take no place from painted ones")
        XCTAssertFalse(OpenKind.story.hasRoom(after: drawn, paints: false, now: now))
        XCTAssertTrue(OpenKind.story.hasRoom(after: [ago(1), ago(3), ago(6)], paints: true, now: now))
        XCTAssertFalse(OpenKind.story.hasRoom(after: [ago(0.5)], paints: true, now: now), "one a day")
        XCTAssertFalse(OpenKind.story.hasRoom(after: [ago(1), ago(2), ago(3), ago(6)], paints: true, now: now))
        XCTAssertFalse(OpenKind.told.hasRoom(after: [ago(2), ago(3)], paints: true, now: now))
        XCTAssertTrue(OpenKind.card.hasRoom(after: [ago(0.1)], paints: true, now: now))
    }

    func testLooksTakeTurns() {
        XCTAssertEqual(PictureLook.offer(after: []), PictureLook.allCases)
        XCTAssertEqual(PictureLook.offer(after: [("ink", false), ("clay", false), ("lino", false), ("paper", true)]), [.painted, .lino, .photo])
        // When most of them were disliked, only the last one rests.
        let all = PictureLook.allCases.map { (look: $0.rawValue, disliked: true) }
        XCTAssertEqual(PictureLook.offer(after: all), [.ink, .lino, .paper, .clay, .photo])
        let rules = OpenPrompt.write(.story, looks: [.ink, .photo])
        XCTAssertTrue(rules.contains("ink (") && rules.contains("photo (") && !rules.contains("clay ("))
        XCTAssertFalse(OpenPrompt.write(.story).contains("\"look\""), "Without a painter there is no look to choose")
        for kind in OpenKind.allCases { XCTAssertTrue(OpenPrompt.write(kind, looks: [.ink]).contains("Answer with JSON only"), kind.rawValue) }
    }

    func testOnlyTheExactPaintedPictureIsAllowed() {
        let name = String(repeating: "a1", count: 32), good = MadeFiles.frame(name)
        XCTAssertEqual(MadeFiles.names(in: good), [name])
        XCTAssertTrue(SVGCheck.isSafe(good))
        for bad in [good.replacingOccurrences(of: "picture:", with: "https://example.com/"), good.replacingOccurrences(of: name, with: "a1"),
                    good.replacingOccurrences(of: " width", with: " onload=\"x\" width"), good.replacingOccurrences(of: "picture:" + name, with: "data:image/jpeg;base64,AA")] {
            XCTAssertFalse(SVGCheck.isSafe(bad), bad)
        }
        // A picture that is not here leaves a dark ground.
        XCTAssertFalse(MadeFiles.filled(good).contains("<image"))
        XCTAssertTrue(MadeFiles.filled(good).contains("<rect"))
    }

    @MainActor func testAPaintedPictureIsKeptAndDrawn() async throws {
        let red = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400)).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 300, height: 400)) }
        let small = try XCTUnwrap(MadeFiles.portrait(try XCTUnwrap(red.jpegData(compressionQuality: 0.9))))
        let size = try XCTUnwrap(UIImage(data: small)).size
        XCTAssertEqual(size, CGSize(width: 880, height: 1100))
        XCTAssertNil(MadeFiles.portrait(Data("no".utf8)))
        let name = try MadeFiles.save(small, .picture)
        let file = try XCTUnwrap(MadeFiles.url(name, .picture))
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(MadeFiles.name(small), name)

        let rendered = await SVGRaster.render(MadeFiles.frame(name))
        let image = try XCTUnwrap(rendered?.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(pixel[0], 200); XCTAssertLessThan(pixel[1], 60)

        // A new file stays; a day later it goes when nothing uses it.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for x in ["used", "left"] { try Data([1]).write(to: folder.appendingPathComponent(x + ".jpg")) }
        MadeFiles.tidy(keeping: ["used"], in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
        MadeFiles.tidy(keeping: ["used"], in: folder, now: Date().addingTimeInterval(90_000))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["used.jpg"])
    }

    func testAStoryIsPainted() throws {
        let name = String(repeating: "b2", count: 32)
        var s = OpenStory(id: "open:s", workID: OpenKind.story.workID, idea: nil, journalID: "j", title: "Benches", words: ["One bench", "Two benches", "No bench"], mood: .warm,
                          world: "A park at dusk", scenes: ["A bench", "Two benches in rain", "Grass"], look: "ink")
        XCTAssertTrue(s.painting.hasPrefix(PictureLook.ink.style) && s.painting.contains("A bench") && s.painting.contains("A park at dusk"))
        XCTAssertFalse(s.painting.contains("One bench"), "The painter does not get the words")
        XCTAssertNil(s.example)
        var none = s
        none.notPainted(giveUp: true)
        XCTAssertNil(none.look, "Without a painter it is drawn")
        s.painted(name)
        XCTAssertEqual(s.example, name)
        XCTAssertTrue(s.painting.contains("reference picture") && s.painting.contains("Two benches in rain"))
        s.notPainted(giveUp: false)
        XCTAssertEqual(s.drawn.count, 1)
        s.notPainted(giveUp: false)
        XCTAssertEqual(s.drawn, [MadeFiles.frame(name), MadeFiles.frame(name)])
        s.painted(name)
        let all = try XCTUnwrap(s.pictures)
        XCTAssertTrue(all.allSatisfy { SVGCheck.isSafe($0) && MadeFiles.names(in: $0) == [name] })
        XCTAssertEqual(SVGCheck.words(all[0]), "One bench")
        XCTAssertEqual(try JSONDecoder().decode(OpenStory.self, from: JSONEncoder().encode(s)), s)
        // One that was waiting before the update.
        let old = #"{"id":"open:o","workID":"open:story","journalID":"j","title":"T","words":["a"],"mood":"calm","world":"w","scenes":["s"],"drawn":[],"tries":0}"#
        XCTAssertNil(try JSONDecoder().decode(OpenStory.self, from: Data(old.utf8)).look)
    }

    func testAThoughtToldBack() throws {
        func answer(_ say: String, _ n: Int = 5) -> String {
            let slides = (0..<n).map { _ in ["say": say, "picture": "A bench"] }
            return String(decoding: try! JSONSerialization.data(withJSONObject: ["title": "Benches", "look": "clay", "world": "A park", "slides": slides, "mood": "calm"] as [String: Any]), as: UTF8.self)
        }
        let line = "You sat down on a bench, and it held you without asking anything at all. Why?"
        let d = try XCTUnwrap(OpenPrompt.draft(answer(line), kind: .told, entry: "")), plan = try XCTUnwrap(d.plan)
        XCTAssertEqual(plan.look, "clay")
        XCTAssertNil(OpenPrompt.draft(answer("Too short here."), kind: .told, entry: ""))
        XCTAssertNil(OpenPrompt.draft(answer(line, 7), kind: .told, entry: ""))
        var s = OpenStory(id: "open:t", workID: OpenKind.told.workID, idea: nil, journalID: "j", title: d.title, words: d.quotes, mood: d.mood, world: plan.world, scenes: plan.scenes, look: "clay")
        XCTAssertTrue(s.isTold)
        for _ in 0..<5 { s.painted(String(repeating: "c3", count: 32)) }
        XCTAssertTrue(s.isDrawn && !s.isDone, "It still has to be spoken")
        s.spoken = ["a", "b", "c", "d", "e"]
        XCTAssertTrue(s.isDone)
        XCTAssertEqual(try XCTUnwrap(s.pictures).map(SVGCheck.words), ["", "", "", "", ""])

        XCTAssertEqual(OpenModel.voice(for: "I walked along the river and thought about what we owe each other."), "af_heart")
        XCTAssertEqual(OpenModel.voice(for: "Hoy caminé junto al río y pensé en lo que nos debemos unos a otros."), "ef_dora")
        XCTAssertNil(OpenModel.voice(for: "Heute bin ich am Fluss entlanggegangen und habe über meine Arbeit nachgedacht."))
    }

    func testWordsOfAComputerVoiceFallIntoPlace() {
        let words = ClipPlan.spread("Stay a while, and stay long.", from: 2, to: 6)
        XCTAssertEqual(words.map(\.text), ["Stay", "a", "while,", "and", "stay", "long."])
        XCTAssertEqual(words.first?.start, 2)
        XCTAssertEqual(words.map(\.start), words.map(\.start).sorted())
        XCTAssertLessThan(words.last!.start, 6)
        XCTAssertTrue(ClipPlan.spread("", from: 0, to: 1).isEmpty)
        XCTAssertEqual(ClipPlan.reading("One"), 3.2)
        XCTAssertEqual(ClipPlan.reading(String(repeating: "word ", count: 40)), 8)

        let second = Int(ClipAudio.rate), tone = (0..<second).map { Float(sin(Double($0) * 0.05)) * 0.3 }
        let quiet = [Float](repeating: 0, count: second)
        let (voice, times) = ClipAudio.line(up: [quiet + tone + quiet, tone])
        XCTAssertEqual(times.count, 2)
        XCTAssertEqual(times[0].end, 1.1, accuracy: 0.2)
        XCTAssertEqual(times[1].start - times[0].end, ClipAudio.breath, accuracy: 0.01)
        XCTAssertEqual(Double(voice.count) / ClipAudio.rate, times[1].end, accuracy: 0.01)
    }

    /// The video of a picture story: whole pictures, one after the other, and nothing else.
    func testAStoryAsAVideoShowsItsPictures() throws {
        func plain(_ color: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 108, height: 135)).image { color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 108, height: 135)) }
        }
        let sound = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: sound) }
        let score = try ClipRenderer.silent(title: "Benches", texts: ["One", "Two"], images: [plain(.red), plain(.blue)], mood: .calm, sound: sound)
        XCTAssertEqual(score.length, 7.4, accuracy: 0.01)
        let picture = try XCTUnwrap(ClipPicture(score, scale: 0.25))
        func middle(at time: Double) throws -> [UInt8] {
            let canvas = try XCTUnwrap(ClipPicture.canvas(scale: 0.25))
            picture.draw(at: time, in: canvas)
            let data = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self), at = canvas.height / 2 * canvas.bytesPerRow + canvas.width / 2 * 4
            return [data[at], data[at + 1], data[at + 2]].sorted()
        }
        let first = try middle(at: 1), second = try middle(at: 5)
        for x in [first, second] { XCTAssertGreaterThan(x[2], 200); XCTAssertLessThan(x[1], 60) }
    }

    func testThePainterSaysNo() throws {
        func result(_ text: String, _ status: Int) throws -> [String: Any] { try OpenModel.result(Data(text.utf8), status: status) }
        XCTAssertEqual(try result(#"{"image":"QQ=="}"#, 200)["image"] as? String, "QQ==")
        XCTAssertThrowsError(try result(#"{"error":"REFUSED"}"#, 422)) { XCTAssertEqual($0 as? OpenModel.Cannot, .refused) }
        XCTAssertThrowsError(try result(#"{"error":"NOT_FOUND"}"#, 404)) { XCTAssertEqual($0 as? OpenModel.Cannot, .notHere) }
        XCTAssertThrowsError(try result(#"{"error":"KEY_MISSING"}"#, 503)) { XCTAssertEqual(($0 as? OpenModel.Problem)?.waits, true) }
    }

    func testRelayRefusalsAreExplained() throws {
        XCTAssertThrowsError(try OpenModel.answer(Data(#"{"error":"KEY_MISSING"}"#.utf8), status: 503)) { XCTAssertEqual(($0 as? OpenModel.Problem)?.waits, true) }
        XCTAssertThrowsError(try OpenModel.answer(Data(), status: 502)) { XCTAssertEqual(($0 as? OpenModel.Problem)?.waits, false) }
        XCTAssertEqual(try OpenModel.answer(Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8), status: 200).text, "ok")
    }

    /// Against the live relay: a sealed machine passes the check, a request is locked to it, and the relay turns
    /// away someone without an account. Skipped without a network; a failed check is a failure.
    @MainActor func testSealedMachinePassesTheCheck() async throws {
        do {
            _ = try await SealedAI.shared.send(rules: "Test", material: "Test", effort: "low", token: "none")
            XCTFail("The relay answered a stranger")
        } catch let p as OpenModel.Problem {
            if p.message.hasPrefix("Could not reach") { throw XCTSkip(p.message) }
            XCTAssertNotNil(SealedAI.shared.checkedAt, p.message)
            XCTAssertTrue(p.waits, p.message)
        }
    }

    /// Against the live server, without an account: it must be turned away before anything reaches a model.
    @MainActor func testHostedModelTurnsStrangersAway() async throws {
        do {
            _ = try await OpenModel.hosted(rules: "Test", material: "Test", effort: "low", token: "none")
            XCTFail("The server answered a stranger")
        } catch let p as OpenModel.Problem {
            if p.message.hasPrefix("Could not reach") { throw XCTSkip(p.message) }
            XCTAssertTrue(p.waits, p.message)
        }
    }

    func testPrivateAIPicksTheSealedRoute() {
        let d = UserDefaults.standard, before = d.object(forKey: OpenModel.privateKey)
        defer { d.set(before, forKey: OpenModel.privateKey) }
        d.removeObject(forKey: OpenModel.privateKey)
        XCTAssertEqual(OpenModel.route, .hosted)
        d.set(true, forKey: OpenModel.privateKey)
        XCTAssertEqual(OpenModel.route, .sealed)
    }

    func testHostedAnswers() throws {
        let found = try OpenModel.answer(Data(#"{"text":"ok","queries":["public benches"],"sources":[{"url":"https://example.com/a"}]}"#.utf8), status: 200)
        XCTAssertEqual(found, .init(text: "ok", queries: ["public benches"], sources: [.init(url: "https://example.com/a", published: nil)]))
        XCTAssertThrowsError(try OpenModel.answer(Data(#"{"text":" "}"#.utf8), status: 200))
        XCTAssertThrowsError(try OpenModel.answer(Data(#"{"error":"OUT_OF_CREDIT"}"#.utf8), status: 503)) { XCTAssertEqual(($0 as? OpenModel.Problem)?.waits, true) }
    }

    func testEntriesAreReadOnceUnlessTheyGrow() {
        let now = Date(), body = String(repeating: "word ", count: 40)
        var j = Journal(id: "j", title: "", body: body, transcript: nil, audioPath: nil, moreAudio: nil, createdAt: now, updatedAt: now,
                        status: .ready, organized: true, deleted: false, dirty: false)
        let since = now.addingTimeInterval(-60)
        XCTAssertTrue(OpenWriter.shouldRead(j, since: since, length: nil))
        XCTAssertFalse(OpenWriter.shouldRead(j, since: since, length: j.body.count))
        XCTAssertFalse(OpenWriter.shouldRead(j, since: now.addingTimeInterval(60), length: nil))
        j.body += String(repeating: "more ", count: 100)
        XCTAssertTrue(OpenWriter.shouldRead(j, since: since, length: body.count))
        j.organized = false
        XCTAssertFalse(OpenWriter.shouldRead(j, since: since, length: nil))
    }

    /// The open model's pieces, and what is said about them, never go to the cloud.
    @MainActor func testOpenPiecesStayOnThePhone() throws {
        let store = WorksStore(), id = Block.openPrefix + UUID().uuidString, now = Date()
        let b = Block(id: id, workID: OpenKind.post.workID, parentID: nil, position: 1, title: "t", stage: .text, body: "b", revisedAt: now,
                      history: [], image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: [],
                      createdAt: now, updatedAt: now, deleted: false)
        store.saveOpen(b, kind: .post)
        XCTAssertTrue(store.feed.contains { $0.id == id })
        // In Projects like everything else, on every account.
        XCTAssertTrue(store.singles().contains { $0.kind == "post" && $0.pieces.contains { $0.id == id } })
        store.toggleThumb(.up, block: b)
        store.toggleThumb(.down, block: b)
        store.markAllDirty()
        XCTAssertEqual(store.thumb(for: id), .down)
        XCTAssertFalse(store.dirtyReactions.contains { $0.blockID == id })
    }

    @MainActor func testAThumbsDownTakesAPieceOutUntilThereIsANewVersion() throws {
        let store = WorksStore()
        var row: [String: Any] = ["id": "ch", "work_id": "w-book", "action": "share", "created_at": "2026-12-20T10:00:00Z",
                                  "revised_at": "2026-12-20T10:00:00Z", "surfaced_at": "2026-12-20T10:00:00Z", "updated_at": "2026-12-22T10:00:00Z"]
        store.applyRemote(work: try XCTUnwrap(WorksStore.work(from: ["id": "w-book", "kind": "book", "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-19T10:00:00Z"])))
        let chapter = try XCTUnwrap(WorksStore.block(from: row))
        store.applyRemote(block: chapter)
        XCTAssertFalse(chapter.isRenewed, "a new picture is no new version")
        XCTAssertEqual(chapter.label(workKind: "book"), "Chapter")
        store.like(chapter)
        store.like(chapter)
        XCTAssertEqual(store.thumb(on: chapter), .up)
        store.toggleThumb(.down, block: chapter)
        XCTAssertFalse(store.feed.contains { $0.id == "ch" })
        XCTAssertTrue(store.disliked.contains { $0.id == "ch" })
        XCTAssertEqual(store.justPutAway?.id, "ch")
        row["updated_at"] = CloudDates.format(Date().addingTimeInterval(60))
        store.applyRemote(block: try XCTUnwrap(WorksStore.block(from: row)))
        XCTAssertFalse(store.feed.contains { $0.id == "ch" }, "a new picture does not bring it back")
        row["surfaced_at"] = row["updated_at"]
        let new = try XCTUnwrap(WorksStore.block(from: row))
        store.applyRemote(block: new)
        XCTAssertTrue(new.isRenewed)
        XCTAssertNil(store.thumb(for: "ch"))
        XCTAssertTrue(store.feed.contains { $0.id == "ch" })
    }

    /// A published piece stays as a line until the Feed is opened again. Only a real rewrite brings it back.
    @MainActor func testAPublishedPieceLeavesTheFeedAndTheReasonForADislikeIsKept() throws {
        let store = WorksStore()
        var row: [String: Any] = ["id": "es", "work_id": "w-essay", "action": "publish", "created_at": "2026-12-20T10:00:00Z",
                                  "revised_at": "2026-12-20T10:00:00Z", "surfaced_at": "2026-12-20T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        store.applyRemote(work: try XCTUnwrap(WorksStore.work(from: ["id": "w-essay", "kind": "essay", "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-19T10:00:00Z"])))
        let essay = try XCTUnwrap(WorksStore.block(from: row))
        store.applyRemote(block: essay)
        store.toggleThumb(.down, block: essay)
        store.sayWhy("Boring", block: essay)
        XCTAssertEqual(store.reactions(for: "es").map(\.note), ["Boring"])
        XCTAssertEqual(store.verdict(on: essay), " [disliked: Boring]")
        XCTAssertTrue(store.disliked.contains { $0.id == "es" }, "a reason is no comment, so the piece stays away")
        store.like(essay)
        XCTAssertEqual(store.verdict(on: essay), " [liked]")
        XCTAssertFalse(store.hasLeft(essay), "a liked piece stays, so that it can be published")
        store.approve(essay)
        XCTAssertTrue(store.hasLeft(essay))
        XCTAssertTrue(store.feed.contains { $0.id == "es" })
        store.clearPublished()
        XCTAssertFalse(store.feed.contains { $0.id == "es" })
        XCTAssertTrue(store.cards.contains { $0.id == "es" })
        let later = CloudDates.format(Date().addingTimeInterval(60))
        row["revised_at"] = later; row["updated_at"] = later
        store.applyRemote(block: try XCTUnwrap(WorksStore.block(from: row)))
        XCTAssertTrue(store.feed.contains { $0.id == "es" }, "the tap was for another text, so it is a draft again")
        row["done_at"] = "2026-12-21T10:00:00Z"
        row["updated_at"] = CloudDates.format(Date().addingTimeInterval(90))
        store.applyRemote(block: try XCTUnwrap(WorksStore.block(from: row)))
        XCTAssertFalse(store.feed.contains { $0.id == "es" }, "a small change to a published piece waits in Projects")
        row["surfaced_at"] = later
        row["updated_at"] = CloudDates.format(Date().addingTimeInterval(120))
        store.applyRemote(block: try XCTUnwrap(WorksStore.block(from: row)))
        XCTAssertTrue(store.feed.contains { $0.id == "es" })
    }

    func testAnUpdatedCardShowsOnlyWhatIsNew() throws {
        let old = "INT. KITCHEN\n\nFour chairs stand there. One is wet. Nobody sits.\n\nThe end comes slowly, as it always does."
        let new = "INT. KITCHEN\n\nFour chairs stand there. Nobody sits. Not yet.\n\nThe end comes slowly, as it always does. Then rain."
        XCTAssertEqual(PieceChanges.sentences(new).joined(), new)
        XCTAssertNil(PieceChanges(from: old, to: old))
        let c = try XCTUnwrap(PieceChanges(from: old, to: new))
        XCTAssertEqual(String(c.onlyNew.characters), "Not yet.\n⋯\nThen rain.")
        XCTAssertEqual(String(c.whole.characters), new)
        XCTAssertFalse(c.isRewrite)
        XCTAssertEqual(c.removed, 0)
        let shorter = try XCTUnwrap(PieceChanges(from: "One. Two. Three.", to: "One. Three."))
        XCTAssertFalse(shorter.hasNew)
        XCTAssertEqual(shorter.removed, 1)
        XCTAssertTrue(try XCTUnwrap(PieceChanges(from: old, to: "All of this is another text.")).isRewrite)
    }

    func testAChangedPieceIsComparedWithWhatWasPublishedOrSeen() {
        let t = Date(timeIntervalSince1970: 1_000_000), at = { (h: Double) in t.addingTimeInterval(h * 3600) }
        let versions = [BlockVersion(at: at(0), body: "a"), BlockVersion(at: at(2), body: "b"), BlockVersion(at: at(4), body: "c"), BlockVersion(at: at(6), body: "d")]
        XCTAssertEqual(PieceChanges.base(of: versions, publishedAt: at(3), looks: [at(5)])?.body, "b")
        XCTAssertNil(PieceChanges.base(of: Array(versions.dropFirst()), publishedAt: at(1), looks: []))
        XCTAssertEqual(PieceChanges.base(of: versions, publishedAt: nil, looks: [at(1), at(7)])?.body, "a", "the versions in between were never seen")
        XCTAssertEqual(PieceChanges.base(of: versions, publishedAt: nil, looks: [])?.body, "c")
    }

    /// The row under a card asks the store what is left to do, also for pieces that never had an approval.
    @MainActor func testAnOpenPieceIsPublishedAndThenImproved() throws {
        let store = WorksStore(), now = Date()
        var b = Block(id: Block.openPrefix + "aa-1", workID: OpenKind.clip.workID, parentID: nil, position: 1, title: "t", stage: .video, body: "b", revisedAt: now,
                      history: [], image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: [],
                      createdAt: now, updatedAt: now, deleted: false)
        XCTAssertEqual(store.publishState(b), .draft)
        b.commonsID = "t-0a1b2c"
        b.doneAt = now.addingTimeInterval(5)
        XCTAssertEqual(store.publishState(b), .out)
        b.revisedAt = now.addingTimeInterval(9)
        XCTAssertEqual(store.publishState(b), .improved)
    }
}

/// The version for friends: nothing syncs, ideas come first, and only general subjects are searched.
final class PhoneOnlyTests: XCTestCase {
    func testSessionsFromBeforeStillSync() throws {
        let old = #"{"access":"a","refresh":"b","expires":1,"userID":"u","email":""}"#
        XCTAssertNil(try JSONDecoder().decode(CloudSync.Session.self, from: Data(old.utf8)).phoneOnly)
        var s = CloudSync.Session(access: "a", refresh: "b", expires: 1, userID: "u", email: "")
        s.phoneOnly = true
        XCTAssertEqual(try JSONDecoder().decode(CloudSync.Session.self, from: JSONEncoder().encode(s)).phoneOnly, true)
    }

    func testIdeaAnswers() throws {
        XCTAssertNil(IdeaPrompt.answer("No idea."))
        let nothing = try XCTUnwrap(IdeaPrompt.answer(#"{"links":[],"new":null,"type":"note","step":"","thinking":[],"question":""}"#))
        XCTAssertEqual(nothing, IdeaPrompt.Answer())
        let a = try XCTUnwrap(IdeaPrompt.answer(#"{"links":["i1","i1"],"new":{"title":" Benches ","summary":"s","area":"Cities"},"type":"dead-end","step":"x","thinking":[{"idea":"i1","text":"t"}],"question":"q?"}"#))
        XCTAssertEqual(a.links, ["i1"])
        XCTAssertEqual(a.new, .init(title: "Benches", summary: "s", area: "Cities"))
        XCTAssertEqual(a.type, .deadEnd)
        XCTAssertEqual(a.thinking, ["i1": "t"])
    }

    /// The first entry starts the map; the second moves the same idea; a hand-made link is kept.
    @MainActor func testEntriesBuildTheMap() throws {
        let atlas = AtlasStore(), now = Date(), title = "Bench " + UUID().uuidString
        func entry(_ id: String) -> Journal {
            Journal(id: id + title, title: "", body: "A bench is a place to wait.", transcript: nil, audioPath: nil, moreAudio: nil, createdAt: now,
                    updatedAt: now, status: .ready, organized: true, deleted: false, dirty: false)
        }
        let one = entry("1"), two = entry("2")
        atlas.apply(.init(new: .init(title: title, summary: "s", area: "Cities"), step: "first"), to: one)
        let idea = try XCTUnwrap(atlas.visiblePages.first { $0.title == title })
        XCTAssertEqual(atlas.domain(idea.domainID)?.title, "Cities")
        XCTAssertEqual(atlas.snippet(forJournal: one.id)?.text, "first")
        XCTAssertTrue(atlas.isMapped(one))
        // Thinking needs two entries.
        atlas.apply(.init(links: [idea.id], thinking: [idea.id: "early"]), to: one)
        XCTAssertNil(atlas.page(idea.id)?.thinking)
        // The same title again is the same idea, and an idea that does not exist is no link.
        atlas.apply(.init(links: ["nowhere"], new: .init(title: title.uppercased(), summary: "", area: ""), step: "second", thinking: [idea.id: "I hold"]), to: two)
        XCTAssertEqual(atlas.visiblePages.filter { $0.title.lowercased() == title.lowercased() }.count, 1)
        XCTAssertEqual(atlas.path(of: idea.id).count, 2)
        XCTAssertEqual(atlas.page(idea.id)?.thinking, "I hold")
        atlas.setLinksByHand(journal: two, pageIDs: [idea.id], type: .note)
        atlas.apply(.init(), to: two)
        XCTAssertEqual(atlas.snippet(forJournal: two.id)?.pageIDs, [idea.id])
        atlas.deletePage(idea.id)
    }

    func testOnlyGeneralSubjectsAreSearched() {
        let entries = ["Yesterday I thought that a bench is a place to wait, for nothing at all."]
        XCTAssertTrue(DiscoverPrompt.isGeneral("history of public benches in cities", entries: entries))
        XCTAssertFalse(DiscoverPrompt.isGeneral("why a bench is a place to wait", entries: entries))
        XCTAssertFalse(DiscoverPrompt.isGeneral("user_a@example.com benches", entries: entries))
        XCTAssertFalse(DiscoverPrompt.isGeneral("benches 0123456789", entries: entries))
        XCTAssertFalse(DiscoverPrompt.isGeneral(String(repeating: "long ", count: 20), entries: entries))
    }

    func testOnlyPagesTheSearchReturnedAreShown() throws {
        let finds: [[String: Any]] = [
            ["n": 1, "title": "A", "url": "https://example.com/a?utm_source=x", "format": "news", "gist": "g"],
            ["n": 2, "title": "Old", "url": "https://example.com/old", "format": "news"],
            ["n": 3, "title": "Made up", "url": "https://example.com/none", "format": "essay"],
            ["n": 4, "title": "V", "url": "https://www.youtube.com/watch?v=abc", "format": "article", "minutes": 9],
        ]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["finds": finds]), as: UTF8.self)
        let sources: [[String: Any]] = [
            ["type": "url", "url": "https://www.example.com/a/", "published_date": "2026-12-20T00:00:00.000Z"],
            ["type": "url", "url": "https://example.com/old", "published_date": "2026-01-01"],
            ["type": "url", "url": "https://www.youtube.com/watch?v=abc", "published_date": NSNull()],
        ]
        let output: [[String: Any]] = [
            ["type": "web_search_call", "action": ["type": "search", "query": "public benches", "sources": sources]],
            ["type": "web_search_call", "action": ["type": "open_page", "url": "https://example.com/opened"]],
            ["type": "reasoning"],
            ["type": "message", "content": [["type": "output_text", "text": text]]],
        ]
        let reply = try OpenModel.answer(JSONSerialization.data(withJSONObject: ["output": output]), status: 200)
        XCTAssertEqual(reply.queries, ["public benches"])
        XCTAssertEqual(reply.sources.last?.url, "https://example.com/opened")
        let now = try XCTUnwrap(CloudDates.parse("2026-12-25T12:00:00Z"))
        let pages = try XCTUnwrap(DiscoverPrompt.pages(reply, now: now))
        XCTAssertEqual(pages.map(\.title), ["A", "V"])
        XCTAssertEqual(pages.map(\.format), [.news, .video])
        XCTAssertEqual(pages[0].published, "2026-12-20")
        XCTAssertNil(DiscoverPrompt.pages(.init(text: "{\"finds\": [{\"url\":\": "), now: now))
    }

    func testDiscoverAnswers() throws {
        let choice = try XCTUnwrap(DiscoverPrompt.choice(#"{"commons":[{"id":"p","idea":"i","role":"gap","why":"w","question":"q"},{"id":"p2","idea":"i","role":"other"}],"subjects":[{"subject":" public  benches ","kind":"film","idea":"i","role":"gap"}]}"#))
        XCTAssertEqual(choice.commons.map(\.id), ["p"])
        XCTAssertEqual(choice.subjects, [.init(text: "public benches", kind: "article")])
        let kept = DiscoverPrompt.kept(#"{"keep":[{"n":2,"idea":"i","role":"extend"},{"n":2,"idea":"i","role":"gap"},{"n":9,"idea":"i","role":"gap"}]}"#, of: 2)
        XCTAssertEqual(kept.map(\.0), [1])
    }

    func testSharedCardGetsItsOwnReason() throws {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 960 540\"></svg>"
        var row: [String: Any] = ["id": "benches-0a1b2c", "url": "https://example.com/benches", "title": "Benches", "source": "Example Review", "author": "",
                                  "format": "article", "hook": "A bench is a place to wait", "gist": "On benches.", "svg": svg, "slides": [svg], "topics": ["cities"]]
        let card = try XCTUnwrap(OpenDiscover.Card(row))
        XCTAssertEqual(card.line, "card-benches-0a1b2c | Example Review | A bench is a place to wait | On benches. | cities")
        let find = card.find(for: .init(id: card.id, idea: "i", role: .gap, why: "w", question: "q"), now: Date())
        XCTAssertTrue(find.id.hasPrefix(Block.openPrefix))
        XCTAssertEqual([find.why, find.question, find.pageIDs[0], find.headline], ["w", "q", "i", "A bench is a place to wait"])
        XCTAssertEqual(find.role, .gap)
        XCTAssertEqual(find.slides?.count, 1)
        XCTAssertNil(find.commonsID)
        row["svg"] = "<svg onload=\"x()\"></svg>"
        XCTAssertNil(OpenDiscover.Card(row))
        let piece = try XCTUnwrap(OpenDiscover.Piece(["id": "p", "author": "a", "title": "t", "svg": svg, "slides": [svg, svg]]))
        XCTAssertEqual(piece.slides?.count, 2)
        XCTAssertNil(OpenDiscover.Piece(["id": "p", "author": "a", "title": "t", "svg": "<svg onload=\"x()\"></svg>", "slides": [svg]])?.slides)
    }

    /// The same as in the Feed: a turned-down card is out of sight, counts as looked at, and can be brought back.
    @MainActor func testADislikedFindCanBeBroughtBack() throws {
        let store = DiscoverStore(), id = "find-" + UUID().uuidString
        let f = Find(id: id, role: .gap, pageIDs: [], title: "t", url: "https://example.com/" + id, source: "s", author: "", format: .article, minutes: nil,
                     publishedOn: nil, gist: "", why: "", question: "", createdAt: Date(), updatedAt: Date(), deleted: false)
        store.applyRemote(find: f)
        let new = store.newCount
        store.toggle(.down, f)
        store.sayWhy("Too basic", f)
        XCTAssertEqual(store.newCount, new - 1)
        XCTAssertFalse(store.visible.contains { $0.id == id })
        XCTAssertEqual(store.disliked.first { $0.find.id == id }?.why, "Too basic")
        store.toggle(.down, f)
        XCTAssertTrue(store.visible.contains { $0.id == id })
        XCTAssertFalse(store.disliked.contains { $0.find.id == id })
    }

    func testDiscoverKeepsItsPace() {
        let now = Date(), day = 86_400.0
        XCTAssertTrue(OpenDiscover.isDue(now: now, looked: nil, tried: nil))
        XCTAssertFalse(OpenDiscover.isDue(now: now, looked: nil, tried: now.addingTimeInterval(-60)))
        XCTAssertFalse(OpenDiscover.isDue(now: now, looked: now.addingTimeInterval(-day / 2), tried: nil))
        // Also when nothing was said since, and when no agent linked what was said.
        XCTAssertTrue(OpenDiscover.isDue(now: now, looked: now.addingTimeInterval(-day), tried: nil))
        XCTAssertFalse(OpenDiscover.mayUseWeb(now: now, last: now.addingTimeInterval(-day / 2)))
        // Every search of the day is listed, not only those of the last look.
        func run(_ hours: Double, _ searches: [String], open: Bool = true) -> DiscoverRun {
            DiscoverRun(id: (open ? Block.openPrefix : "") + "\(hours)", startedAt: now.addingTimeInterval(-hours * 3600), summary: "", searches: searches)
        }
        XCTAssertEqual(DiscoverStore.searches([run(1, ["a"]), run(5, ["b", "a"]), run(40, ["old"]), run(2, ["agent"], open: false)], open: true), ["a", "b"])
        // After an entry: twice a day, and not twice in an hour.
        XCTAssertTrue(OpenDiscover.mayAnswer(now: now, answered: [], tried: nil))
        XCTAssertFalse(OpenDiscover.mayAnswer(now: now, answered: [], tried: now.addingTimeInterval(-600)))
        XCTAssertTrue(OpenDiscover.mayAnswer(now: now, answered: [now.addingTimeInterval(-7200), now.addingTimeInterval(-day - 60)], tried: now.addingTimeInterval(-7200)))
        XCTAssertFalse(OpenDiscover.mayAnswer(now: now, answered: [now.addingTimeInterval(-7200), now.addingTimeInterval(-9000)], tried: now.addingTimeInterval(-7200)))
        XCTAssertTrue(OpenDiscover.mayUseWeb(now: now, last: now.addingTimeInterval(-day)))
    }

    /// The works agent's cards for the commons stay out of sight, unless they were looked at before.
    @MainActor func testDiscoverComesFromTheOpenModel() {
        func find(_ id: String) -> Find {
            Find(id: id, role: .gap, pageIDs: [], title: id, url: "https://example.com/" + id, source: "s", author: "", format: .article, minutes: nil,
                 publishedOn: nil, gist: "", why: "", question: "", createdAt: Date(), updatedAt: Date(), deleted: false)
        }
        XCTAssertEqual(DiscoverStore.heldBack([find("a"), find("b"), find("open:c")], touched: ["b"]), ["a"])

        let store = DiscoverStore(), open = find("open:" + UUID().uuidString)
        let run = DiscoverRun(id: "open:r", startedAt: Date().addingTimeInterval(-60), summary: "", searches: ["benches"])
        store.addOpen([open], run: run)
        store.addNote("More", open)
        XCTAssertFalse(store.dirtyReactions.contains { $0.findID == open.id })
        store.applyRemote(runs: [DiscoverRun(id: "drun_1", startedAt: Date(), summary: "", searches: [])])
        XCTAssertEqual(DiscoverStore.lastRun(store.runs, open: true)?.id, "open:r")
        XCTAssertEqual(DiscoverStore.lastRun(store.runs, open: false)?.id, "drun_1")
    }

    private func piece(_ id: String, _ body: String, kind: OpenKind = .piece, from journals: [String], at: Date) -> Block {
        Block(id: id, workID: kind.workID(idea: "idea_1"), parentID: nil, position: 0, title: "A title", stage: .text, body: body, revisedAt: at, history: [],
              image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: journals, createdAt: at, updatedAt: at, deleted: false)
    }

    func testWhichOlderPiecesAnEntryMayChange() {
        let now = Date(), before = now.addingTimeInterval(-86_400)
        let entry = Journal(id: "new", title: "", body: "", createdAt: now, updatedAt: now, status: .ready, organized: true, deleted: false, dirty: false)
        let there = [
            piece("open:a", "Old.", from: ["one"], at: before), piece("open:down", "Old.", from: ["one"], at: before),
            piece("open:card", "Old.", kind: .card, from: ["one"], at: before), piece("open:other", "Old.", from: ["elsewhere"], at: before),
            piece("open:done", "Old.", from: ["one", "new"], at: before), piece("open:later", "Old.", from: ["one"], at: now.addingTimeInterval(60)),
            piece("claude", "Old.", from: ["one"], at: before),
        ]
        XCTAssertEqual(OpenRenewal.candidates(there, entry: entry, steps: ["one"], isDown: { $0.id == "open:down" }).map(\.id), ["open:a"])
        XCTAssertTrue(OpenRenewal.mayRenew([now.addingTimeInterval(-100), now.addingTimeInterval(-90_000)], now: now))
        XCTAssertFalse(OpenRenewal.mayRenew([now.addingTimeInterval(-100), now.addingTimeInterval(-200)], now: now))
    }

    func testAnOlderPieceOnlyChangesWhenSomethingIsNew() {
        let old = piece("open:a", "Benches belong to everyone. A city needs them.", from: ["one"], at: Date())
        XCTAssertNil(OpenRenewal.answer(#"{"piece": null}"#, pieces: [old]))
        XCTAssertNil(OpenRenewal.answer(#"{"piece": 2, "title": "t", "body": "Benches belong to everyone. Nobody needs them now."}"#, pieces: [old]))
        XCTAssertNil(OpenRenewal.answer(#"{"piece": 1, "title": "t", "body": "Benches belong to everyone. A city needs them."}"#, pieces: [old]))
        XCTAssertNil(OpenRenewal.answer(#"{"piece": 1, "title": "t", "body": "No."}"#, pieces: [old]))
        let new = OpenRenewal.answer(#"{"piece": 1, "title": "", "body": "Benches belong to everyone. A city needs people who look after them."}"#, pieces: [old])
        XCTAssertEqual(new?.piece.id, "open:a")
        XCTAssertEqual(new?.draft.title, "A title")
        XCTAssertTrue(OpenRenewal.rules.contains(OpenSafety.limits))
    }

    func testWorksPerIdea() {
        XCTAssertEqual(OpenKind(workID: OpenKind.card.workID(idea: "idea_1")), .card)
        XCTAssertEqual(OpenKind(workID: OpenKind.post.workID), .post)
        XCTAssertNil(OpenKind(workID: "essay-1"))
    }

    func testPublishingAnswers() {
        XCTAssertNil(PublishPrompt.about(#"{"summary":"s","subjects":[]}"#))
        XCTAssertEqual(PublishPrompt.about(#"{"summary":"s","subjects":["benches",""],"care":""}"#), .init(summary: "s", subjects: ["benches"], care: ""))
        for code in ["TOO_MANY", "NOT_CHECKED", "CHECK_FAILED", "BANNED"] { XCTAssertFalse(PublishPrompt.explain(code).contains("_"), code) }
        for reason in ["hate", "spam", "something new"] { XCTAssertFalse(PublishPrompt.refused(reason).contains(reason)) }
        XCTAssertTrue(PublishPrompt.refused("spam", book: true).contains("chapters"))
    }

    /// `commons_publish_now` compares the words in this order.
    func testWordsReadBeforePublishing() {
        let now = Date()
        let b = Block(id: "b", workID: "w", parentID: nil, position: 1, title: "", stage: .image, body: "Body", revisedAt: now, history: [], image: nil,
                      caption: "Cap", action: .none, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: [], createdAt: now, updatedAt: now, deleted: false,
                      svg: "<svg>1</svg>", slides: ["<svg>2</svg>", "<svg>3</svg>"])
        XCTAssertEqual(PublishJob.words(b, title: "Work", about: .init(summary: "S", subjects: ["x", "y"], care: "never sent")),
                       ["Work", "Body", "<svg>1</svg>", "<svg>2</svg><svg>3</svg>", "Cap", "S", "x", "y"])
        XCTAssertEqual(PublishJob.ownWords(b, title: "Work", about: .init(summary: "S", subjects: ["x"], care: "never sent")),
                       ["Work", "Body", "<svg>1</svg>", "<svg>2</svg><svg>3</svg>", "S", "x"])
    }

    /// A tap on Publish is about the words that were on the screen.
    func testATapCountsForWhatWasSeen() throws {
        let now = Date()
        var seen = Block(id: "open:b", workID: "w", parentID: nil, position: 1, title: "T", stage: .text, body: "Body", revisedAt: now, history: [], image: nil,
                         caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: [], createdAt: now, updatedAt: now, deleted: false)
        var later = seen
        later.svg = "<svg>1</svg>"
        XCTAssertTrue(PublishJob.same(seen, later))
        seen.svg = "<svg>0</svg>"
        XCTAssertFalse(PublishJob.same(seen, later))
        later = seen
        later.body = "Other"
        XCTAssertFalse(PublishJob.same(seen, later))
        // It waits in a file while the app is closed.
        var job = PublishJob(block: seen, name: "Name")
        job.stop = .care("It names someone.")
        let back = try JSONDecoder().decode(PublishJob.self, from: JSONEncoder().encode(job))
        XCTAssertEqual(back.stop, job.stop)
        XCTAssertTrue(PublishJob.same(back.block, seen))
    }

    func testWhatStopsPublishing() {
        typealias E = CloudSync.CloudError
        // A bad connection is tried again, but not forever.
        XCTAssertNil(PublishJob.stop(for: URLError(.timedOut), tries: 1))
        XCTAssertNil(PublishJob.stop(for: E(message: "x", code: "CHECK_FAILED"), tries: 4))
        guard case .failed(let text)? = PublishJob.stop(for: E(message: "x", code: "CHECK_FAILED"), tries: 5) else { return XCTFail() }
        XCTAssertFalse(text.contains("_"))
        XCTAssertEqual(PublishJob.stop(for: E(message: "No.", code: E.refused), tries: 1), .refused("No."))
        // The database's own words arrive as the message.
        XCTAssertEqual(PublishJob.stop(for: E(message: "TOO_MANY"), tries: 1), .failed(PublishPrompt.explain("TOO_MANY")))
        XCTAssertEqual(PublishJob.stop(for: OpenModel.Problem(message: "Limit", waits: true), tries: 1), .failed("Limit"))
        XCTAssertNil(PublishJob.stop(for: OpenModel.Problem(message: "Busy"), tries: 1))
    }

    /// Only words that changed are checked again.
    func testBookFingerprint() {
        XCTAssertEqual(BookShelf.fingerprint(["a", "b", ""]), BookShelf.fingerprint(["a", "b", ""]))
        XCTAssertNotEqual(BookShelf.fingerprint(["a", "b", ""]), BookShelf.fingerprint(["ab", "", ""]))
    }

    func testTheTotalLimitWaitsAndSaysSo() {
        XCTAssertThrowsError(try OpenModel.answer(Data(#"{"error":"TOTAL_REACHED"}"#.utf8), status: 429)) { error in
            XCTAssertEqual((error as? OpenModel.Problem)?.waits, true)
            XCTAssertTrue(error.localizedDescription.contains("journal"))
        }
    }
}

// MARK: - Books

final class BookTests: XCTestCase {
    private func block(_ id: String, _ work: String, _ position: Double, title: String = "t", more: [String: Any] = [:]) throws -> Block {
        try XCTUnwrap(WorksStore.block(from: ["id": id, "work_id": work, "position": position, "title": title, "body": "b",
                                              "created_at": "2026-12-20T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"].merging(more) { $1 }))
    }

    @MainActor private func shelf(_ works: [(String, String)]) throws -> WorksStore {
        let store = WorksStore()
        for (id, kind) in works {
            store.applyRemote(work: try XCTUnwrap(WorksStore.work(from: ["id": id, "title": id, "kind": kind, "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-19T10:00:00Z"])))
        }
        return store
    }

    @MainActor func testAPieceSaysWhereItBelongs() throws {
        let name = UUID().uuidString, store = try shelf([("book" + name, "book"), ("cards" + name, "card"), ("essays" + name, "essay")])
        let prologue = try block("a" + name, "book" + name, 10, title: "Prologue — The Breath"), arrival = try block("b" + name, "book" + name, 20, title: "Arrival")
        let card = try block("c" + name, "cards" + name, 10), essay = try block("d" + name, "essays" + name, 10)
        for b in [prologue, arrival, card, essay] { store.applyRemote(block: b) }
        XCTAssertEqual(store.placement(of: prologue)?.part, "Prologue")
        XCTAssertEqual(store.placement(of: arrival)?.part, "Chapter 2")
        XCTAssertEqual(store.placement(of: arrival)?.work.title, "book" + name)
        XCTAssertEqual(store.placement(of: essay)?.part, "Essay")
        XCTAssertNil(store.placement(of: card), "a single piece belongs to no collection")
        XCTAssertTrue(store.collections().contains { $0.id == "essays" + name })
        XCTAssertFalse(store.collections().contains { $0.id == "cards" + name })
        XCTAssertTrue(store.singles().first { $0.kind == "card" }?.pieces.contains { $0.id == card.id } == true)
    }

    @MainActor func testMakingChangingAndTakingApart() throws {
        let name = UUID().uuidString, store = try shelf([("essays" + name, "essay"), ("cards" + name, "card"), ("idea" + name, "book")])
        let one = "a" + name, two = "b" + name, card = "c" + name, book = "idea" + name
        store.applyRemote(block: try block(one, "essays" + name, 10))
        store.applyRemote(block: try block(two, "essays" + name, 20))
        store.applyRemote(block: try block(card, "cards" + name, 10))
        let idea = try block("i" + name, book, 0, more: ["gathers": [card, one], "action": "none"])
        store.applyRemote(block: idea)
        XCTAssertTrue(idea.isBookIdea)
        XCTAssertEqual(idea.label(workKind: "book"), "Book idea")
        XCTAssertFalse(store.collections().contains { $0.id == book }, "an idea is no book yet")

        store.gather([card, one], into: book, title: "Four Chairs", at: Date())
        XCTAssertEqual(store.blocks(in: book).map(\.id), [card, one])
        XCTAssertEqual(store.blocks(in: "essays" + name).map(\.id), [two])
        XCTAssertFalse(store.feed.contains { $0.id == idea.id })
        XCTAssertEqual(store.blocks.first { $0.id == card }.flatMap { store.placement(of: $0)?.part }, "Quote card")
        XCTAssertEqual(store.blocks.first { $0.id == one }.flatMap { store.placement(of: $0)?.part }, "Chapter 1")

        store.gather([one, two], into: book, title: "Four Chairs", at: Date())
        XCTAssertEqual(store.blocks(in: book).map(\.id), [one, two])
        XCTAssertEqual(store.blocks(in: "cards" + name).map(\.id), [card])

        store.gather([], into: book, title: "Four Chairs", at: Date())
        XCTAssertNil(store.work(book))
        XCTAssertEqual(store.blocks(in: "essays" + name).map(\.id), [one, two])
    }

    @MainActor func testOnlyUnpublishedSinglesArePlaced() throws {
        let card = try block("open:card-1", OpenKind.card.workID, 10), piece = try block("open:piece-1", OpenKind.piece.workID, 10)
        var out = card
        out.commonsID = "card-1"
        XCTAssertTrue(BookShelf.mayPlace(card, placed: [], publishing: []))
        XCTAssertFalse(BookShelf.mayPlace(card, placed: [card.id], publishing: []), "taken out by hand, it stays out")
        XCTAssertFalse(BookShelf.mayPlace(card, placed: [], publishing: [card.id]))
        XCTAssertFalse(BookShelf.mayPlace(out, placed: [], publishing: []), "nothing moves in public by itself")
        XCTAssertFalse(BookShelf.mayPlace(piece, placed: [], publishing: []), "a chapter is chosen with more care")
        XCTAssertNil(card.adds, "older pieces have none")
        XCTAssertEqual(PlacePrompt.answer(#"{"places": [{"piece": 2, "book": 1}, {"piece": 2, "book": 2}, {"piece": 9, "book": 1}]}"#, pieces: 3, books: 2), [1: 0])
        XCTAssertEqual(PlacePrompt.answer(#"{"places": []}"#, pieces: 3, books: 2), [:])
        XCTAssertNil(PlacePrompt.answer("no", pieces: 3, books: 2))
    }

    /// A book of the works agent goes on with pieces that are only on this phone.
    @MainActor func testAnOlderBookGoesOn() throws {
        let name = UUID().uuidString.lowercased(), store = try shelf([("book" + name, "book"), ("script" + name, "script")])
        let book = "book" + name, one = "a" + name, new = "open:new-" + name
        store.applyRemote(block: try block("p" + name, book, 10, title: "Prologue"))
        store.applyRemote(block: try block(one, book, 20, title: "Chapter 1 — Arrival"))
        store.saveOpen(try block(new, OpenKind.piece.workID, 10, title: "The Edge"), kind: .piece)
        XCTAssertTrue(BookShelf.grows(try XCTUnwrap(store.work(book))))
        XCTAssertFalse(BookShelf.grows(try XCTUnwrap(store.work("script" + name))))
        XCTAssertTrue(store.canGather(into: book).contains { $0.id == new })
        let time = store.work(book)?.updatedAt

        store.join(new, to: book)
        XCTAssertEqual(store.blocks(in: book).map(\.id), ["p" + name, one, new])
        XCTAssertEqual(store.blocks.first { $0.id == new }.flatMap { store.placement(of: $0)?.part }, "Chapter 2")
        store.update(book: book) { $0.gaps = "Who pays?" }
        XCTAssertEqual(store.work(book)?.gaps, "Who pays?")
        XCTAssertEqual(store.work(book)?.updatedAt, time, "the next change in the database still wins")

        // Taken apart on the website: the piece is not lost.
        store.applyRemote(work: try XCTUnwrap(WorksStore.work(from: ["id": book, "title": "t", "kind": "book", "deleted": true, "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-30T10:00:00Z"])))
        XCTAssertNil(store.blocks.first { $0.id == new }?.bookID)
    }

    func testBookRowsRoundTrip() throws {
        let b = try block("b1", "w1", 10, more: ["book_id": "w2", "book_position": 30, "surfaced_at": "2026-12-20T10:00:00Z"])
        XCTAssertEqual(b.homeID, "w2")
        XCTAssertEqual(b.place, 30)
        XCTAssertEqual(WorksStore.block(from: WorksStore.row(from: b)), b)
    }

    func testAnswersAboutBooks() {
        let text = #"""
        {"joins": [{"piece": 2, "book": 1, "missing": "Who pays?"}, {"piece": 2, "book": 1}, {"piece": 9, "book": 1}, {"piece": 1, "book": 3}],
         "book": {"question": "q", "title": "Without Money", "pieces": [3, 1, 3, 99, 4], "pitch": "p", "summary": "s", "missing": "m"}}
        """#
        let a = BookPrompt.answer(text, pieces: 5, books: 1)
        XCTAssertEqual(a?.joins, [.init(piece: 1, book: 0, missing: "Who pays?")])
        XCTAssertEqual(a?.book?.pieces, [2, 0, 3])
        XCTAssertNil(BookPrompt.answer(#"{"joins": [], "book": {"title": "T", "pieces": [1, 2], "pitch": "p"}}"#, pieces: 5, books: 0)?.book)
        XCTAssertEqual(BookPrompt.answer(#"{"joins": [], "book": null}"#, pieces: 5, books: 0), .init(joins: [], book: nil))
        XCTAssertNil(BookPrompt.answer("no", pieces: 5, books: 0))
    }

    func testIdeasForBooksKeepTheirPace() {
        let now = Date(), day = 86_400.0
        XCTAssertTrue(BookShelf.mayPropose(ideas: [now.addingTimeInterval(-8 * day)], now: now))
        XCTAssertFalse(BookShelf.mayPropose(ideas: [now.addingTimeInterval(-3 * day)], now: now))
        XCTAssertTrue(BookShelf.shouldLook(newest: now, last: nil, pieces: 4, books: 0, mayPropose: true))
        XCTAssertFalse(BookShelf.shouldLook(newest: now, last: nil, pieces: 3, books: 0, mayPropose: true))
        XCTAssertFalse(BookShelf.shouldLook(newest: now, last: now, pieces: 9, books: 1, mayPropose: true))
        XCTAssertTrue(BookShelf.shouldLook(newest: now, last: now.addingTimeInterval(-day), pieces: 1, books: 1, mayPropose: false))
    }
}

final class DailyNoteTests: XCTestCase {
    private var calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Berlin")!; return c }()
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func planned(_ r: inout DailyNote.Record, _ now: Date, _ minutes: Int = 19 * 60, newest: Date? = nil, question: String? = nil) -> DailyNote.Record.Planned? {
        r.plan(now: now, minutes: minutes, newest: newest, question: question, calendar: calendar)
        return r.planned
    }

    func testNothingWaitingMeansNoNotification() {
        var r = DailyNote.Record()
        XCTAssertNil(planned(&r, at(10, 12)))
    }

    func testNextTimeTodayOrTomorrow() {
        var r = DailyNote.Record()
        XCTAssertEqual(planned(&r, at(10, 12), newest: at(10, 11))?.at, at(10, 19))
        r = DailyNote.Record()
        XCTAssertEqual(planned(&r, at(10, 19, 30), 19 * 60 + 15, newest: at(10, 11))?.at, at(11, 19, 15))
        // Midnight is a time like any other.
        r = DailyNote.Record()
        XCTAssertEqual(planned(&r, at(10, 12), 0, newest: at(10, 11))?.at, at(11, 0))
    }

    func testCardGoesFirstAndEachIsToldOnce() {
        var r = DailyNote.Record()
        XCTAssertEqual(planned(&r, at(10, 12), newest: at(10, 11), question: "Why?")?.kind, .card)
        // It was shown at 19:00 and the card is still not looked at: now the question, on the next day.
        XCTAssertEqual(planned(&r, at(10, 20), newest: at(10, 11), question: "Why?"),
                       DailyNote.Record.Planned(at: at(11, 19), made: at(10, 20), kind: .question, question: "Why?"))
        XCTAssertNil(planned(&r, at(11, 20), newest: at(10, 11), question: "Why?"))
        XCTAssertEqual(planned(&r, at(11, 21), newest: at(11, 20), question: "Why?")?.kind, .card)
        XCTAssertEqual(planned(&r, at(11, 21), newest: at(10, 11), question: "What else?")?.kind, .question)
    }

    func testNeverTwiceOnOneDay() {
        var r = DailyNote.Record()
        _ = planned(&r, at(10, 7), 8 * 60, newest: at(10, 6))
        // Shown at 8:00, then the time is moved to the evening.
        XCTAssertEqual(planned(&r, at(10, 9), 19 * 60, newest: at(10, 8, 30))?.at, at(11, 19))
    }

    /// One that was taken back before its time, because the app was opened, was not shown.
    func testTakenBackIsNotTold() {
        var r = DailyNote.Record()
        _ = planned(&r, at(10, 12), question: "Why?")
        r.settle(now: at(10, 13))
        r.planned = nil
        XCTAssertEqual(planned(&r, at(10, 14), question: "Why?")?.at, at(10, 19))
    }

    func testRecordIsKept() throws {
        var r = DailyNote.Record()
        XCTAssertEqual(try JSONDecoder().decode(DailyNote.Record.self, from: JSONEncoder().encode(r)), r)
        _ = planned(&r, at(10, 12), question: "Why?")
        XCTAssertEqual(try JSONDecoder().decode(DailyNote.Record.self, from: JSONEncoder().encode(r)), r)
    }
}
