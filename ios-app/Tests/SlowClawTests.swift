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
    /// Same tokens and vectors as the Python prototype the book and Discover were tuned with.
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
        XCTAssertGreaterThan(BookEngine.similarity(a, b), BookEngine.similarity(a, c) + 0.2)
    }
}

// MARK: - Book

final class BookOrganizerTests: XCTestCase {
    private func v(_ angleDegrees: Double, plane: Int = 0) -> [Float] {
        var out = [Float](repeating: 0, count: 8)
        let a = angleDegrees * .pi / 180
        out[plane * 2] = Float(cos(a)); out[plane * 2 + 1] = Float(sin(a))
        return out
    }

    func testRepeatJournalsAreRecognised() {
        let a = String(repeating: "We talked about the food hub and how profit could be returned to every shopper each month. ", count: 6)
        let b = "Intro. " + a.replacingOccurrences(of: "each month", with: "every month")
        XCTAssertTrue(BookOrganizer.isRepeatJournal(b, of: a))
        XCTAssertFalse(BookOrganizer.isRepeatJournal("A walk by the harbour this morning before work, slow and quiet.", of: a))
    }

    func testLightCleanKeepsWords() {
        XCTAssertEqual(BookOrganizer.lightClean("so I I think, um, yeah the food hub matters"), "So I think, the food hub matters.")
    }

    func testVoiceCheck() {
        let source = "I clicked the chess app and the urge was so strong, but I paused and watched it."
        XCTAssertGreaterThanOrEqual(BookOrganizer.voiceKept(edited: "I clicked the chess app; the urge was strong, but I paused and watched it.", source: source), 0.85)
        XCTAssertLessThan(BookOrganizer.voiceKept(edited: "Mindful curiosity dissolves cravings.", source: source), 0.6)
    }

    func testSegmentsCutWhereMeaningTurns() {
        let vectors = (0..<6).map { _ in v(0) } + (0..<6).map { _ in v(0, plane: 2) }
        let segs = BookOrganizer.segments(vectors)
        XCTAssertEqual(segs.first, 0..<6)
        XCTAssertEqual(segs.last?.upperBound, 12)
    }

    func testCentralPassageStartsWhereAThoughtStarts() {
        let sentences = ["And then it went on and on for a while.",
                         "I think the food hub should return its profits to the people who shop there every month.",
                         "That would make people curious about why a shop gives money back.",
                         "Curiosity is how the idea of zero profit could spread from person to person.",
                         "It is a small change with a large meaning for how we trade."]
        let vectors = sentences.indices.map { v(Double($0)) }
        let p = BookOrganizer.centralPassage(sentences, vectors, in: 0..<5)
        XCTAssertNotNil(p)
        XCTAssertFalse(p!.text.hasPrefix("And"))
    }

    // MARK: Arrangement (expected values come from tools/prototype/arrange.py on the same inputs)

    private func costs(_ vectors: [[Float]]) -> BookOrganizer.Matrix {
        let sim = BookOrganizer.similarityMatrix(vectors)
        var cost = BookOrganizer.Matrix(n: vectors.count)
        for a in vectors.indices {
            for b in vectors.indices where a != b {
                let s: Float = sim[a, b]
                cost[a, b] = 1 - s
            }
        }
        return cost
    }

    func testShortestPathPutsALineBackInOrder() {
        let angles: [Double] = [0, 50, 10, 40, 20, 30, 60]
        let line: [[Float]] = angles.map { v($0) }
        let path: [Int] = BookOrganizer.shortestPath(costs(line))
        XCTAssertTrue(path == [0, 2, 4, 5, 3, 1, 6] || path == [6, 1, 3, 5, 4, 2, 0], "\(path)")
    }

    func testShortestPathMatchesBruteForceAndRespectsTheBound() {
        var points: [[Float]] = []
        for i in 0..<7 {
            var point: [Float] = []
            for d in 0..<4 {
                let angle: Double = Double(i) * Double(d + 2) * 1.3 + Double(d)
                point.append(Float(sin(angle)))
            }
            points.append(BookEngine.normalized(point))
        }
        let cost = costs(points)
        var best = Float.infinity
        func permute(_ chosen: [Int], _ left: [Int]) {
            if left.isEmpty { best = min(best, BookOrganizer.pathCost(chosen, cost)); return }
            for (k, x) in left.enumerated() {
                var rest = left
                rest.remove(at: k)
                permute(chosen + [x], rest)
            }
        }
        permute([], Array(0..<7))
        let path = BookOrganizer.shortestPath(cost)
        XCTAssertEqual(Set(path), Set(0..<7))
        XCTAssertEqual(BookOrganizer.pathCost(path, cost), best, accuracy: 1e-4)   // 3.6176; the next best path is 3.84
        XCTAssertEqual(best, 3.6176, accuracy: 1e-3)
        XCTAssertLessThanOrEqual(BookOrganizer.lowerBound(cost), best + 1e-4)     // 3.5351
    }

    func testChapterCutsAreTheBestAllowedOnes() {
        var vectors: [[Float]] = []
        for i in 0..<6 { vectors.append(v(Double(i) * 3)) }
        for i in 0..<6 { vectors.append(v(Double(i) * 3, plane: 1)) }
        let sim = BookOrganizer.similarityMatrix(vectors)
        let order: [Int] = Array(0..<12)
        let everywhere: Set<Int> = Set(1..<12)
        let firstHalf: [Int] = Array(0..<6), secondHalf: [Int] = Array(6..<12)
        XCTAssertEqual(BookOrganizer.cutChapters(order, sim, k: 2, allowed: everywhere, lo: 4, hi: 12), [firstHalf, secondHalf])
        // The natural cut is not allowed: the best remaining one is used.
        let fewCuts: Set<Int> = [5, 9]
        let shortStart: [Int] = Array(0..<5), longEnd: [Int] = Array(5..<12)
        XCTAssertEqual(BookOrganizer.cutChapters(order, sim, k: 2, allowed: fewCuts, lo: 4, hi: 12), [shortStart, longEnd])
        // Three chapters are impossible with one allowed cut: as many as fit.
        let oneCut: Set<Int> = [6]
        XCTAssertEqual(BookOrganizer.cutChapters(order, sim, k: 3, allowed: oneCut, lo: 4, hi: 12), [firstHalf, secondHalf])
    }

    func testBookKeepsThemesApartAndSpokenThoughtsTogether() {
        var ps: [OrgPassage] = []
        for i in 0..<4 { ps.append(OrgPassage(vector: v(Double(3 - i) * 3), day: 20260901 + i, journal: "j\(i)", seq: 0)) }
        for i in 0..<4 { ps.append(OrgPassage(vector: v(Double(i) * 3, plane: 2), day: 20260902 + i, journal: "k\(i)", seq: 0)) }
        // Passage 3 was said right after passage 0, in the same sitting.
        ps[0].journal = "a"; ps[3].journal = "a"; ps[3].seq = 1
        let chapters = BookOrganizer.organize(ps)
        let found: Set<Set<Int>> = Set(chapters.map { Set($0) })
        let expected: Set<Set<Int>> = [Set(0..<4), Set(4..<8)]
        XCTAssertEqual(found, expected)
        let order: [Int] = chapters.flatMap { $0 }
        let first: Int = order.firstIndex(of: 0) ?? -1
        let second: Int = order.firstIndex(of: 3) ?? -1
        XCTAssertEqual(second, first + 1)
        XCTAssertEqual(BookOrganizer.organize(ps), chapters)   // same passages, same book
    }

    func testGapsAreJumpsThatWereNotSpokenThrough() {
        let angles: [Double] = [0, 2, 4, 6, 8, 88, 90, 92, 94, 96]
        var ps: [OrgPassage] = []
        for (i, angle) in angles.enumerated() { ps.append(OrgPassage(vector: v(angle), day: 20260901, journal: "j\(i)", seq: 0)) }
        let all: [Int] = Array(0..<10)
        let found = BookOrganizer.gaps([all], ps)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.before, 4)
        XCTAssertEqual(found.first?.after, 5)
        // The same jump inside one sitting is how the thought was spoken: not a gap.
        ps[4].journal = "a"; ps[5].journal = "a"; ps[5].seq = 1
        XCTAssertTrue(BookOrganizer.gaps([all], ps).isEmpty)
    }

    func testLonersWait() {
        var vs = (0..<20).map { v(Double($0)) }
        vs.append(v(0, plane: 3))
        XCTAssertEqual(BookOrganizer.loners(vs), [20])
    }

    func testKeyphrasesAreDistinctive() {
        let food = ["The food hub returns profits to shoppers.", "A zero profit food hub builds trust.", "Members volunteer on Saturdays."]
        let mind = ["Meditation shows sensations change.", "In meditation I watch cravings.", "Breathing slowly at dawn."]
        let travel = ["Trains across the mountains.", "A ferry to the island.", "Packing light for trips."]
        let k = BookOrganizer.keyphrases(groups: [food, mind, travel])
        XCTAssertEqual(k[0].first, "food hub")
        XCTAssertEqual(k[1].first, "meditation")
    }

    func testOldBookNodesStillDecode() throws {
        let json = #"{"id":"n1","journalID":null,"text":"t","vectorData":"","language":"en","position":1,"chapter":0,"chapterTitle":"","x":0.5,"y":0.5,"createdAt":0,"updatedAt":0,"deleted":false,"dirty":false}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        let node = try d.decode(BookNode.self, from: Data(json.utf8))
        XCTAssertEqual(node.kind, .passage)
        XCTAssertFalse(node.polished)
    }
}

// MARK: - News

final class NewsTests: XCTestCase {
    func testTopicsStayGeneral() {
        XCTAssertEqual(NewsTopics.sanitize(" Electric cars. "), "Electric cars")
        XCTAssertNil(NewsTopics.sanitize("call 555 1234567"))
        XCTAssertNil(NewsTopics.sanitize("user_a@example.com"))
        XCTAssertNil(NewsTopics.sanitize("a"))
        XCTAssertNil(NewsTopics.sanitize("one two three four five"))
    }

    func testRSSParsing() {
        let xml = """
        <?xml version="1.0"?><rss><channel><title>Feed</title>
        <item><title>Rain returns to the valley - Example News</title><link>https://example.com/a</link>
        <pubDate>Tue, 03 Nov 2026 14:00:00 GMT</pubDate><source url="https://example.com">Example News</source></item>
        <item><title>No link here</title></item>
        </channel></rss>
        """
        let items = RSSParser.parse(Data(xml.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "Rain returns to the valley")
        XCTAssertEqual(items[0].source, "Example News")
        XCTAssertNotNil(items[0].published)
    }

    func testOnlyTheTopicGoesInTheQuery() throws {
        let url = try XCTUnwrap(NewsStore.searchURL("electric cars", locale: Locale(identifier: "en_US")))
        XCTAssertEqual(url.host, "news.google.com")
        XCTAssertTrue(url.absoluteString.contains("q=electric%20cars%20when:3d"))
        XCTAssertTrue(NewsStore.searchURL("open source coding agents", days: 7)!.absoluteString.contains("when:7d"))
    }
}

// MARK: - Discover

final class DiscoverTests: XCTestCase {
    func testQueriesAreSpecificButPrivate() {
        XCTAssertEqual(NewsTopics.sanitizeQuery("cooperative supermarkets returning profits"), "cooperative supermarkets returning profits")
        XCTAssertNil(NewsTopics.sanitizeQuery("food"))
        XCTAssertNil(NewsTopics.sanitizeQuery("call me on 0151 2345678 about the hub"))
        XCTAssertNil(NewsTopics.sanitizeQuery("mail user_a@example.com the zero profit plan"))
    }

    func testNamedThingsNeverIncludePeopleOrPlaces() {
        let names = ThemeSearches.namedThings(in: ["Yesterday Anoop said DeepMind and OpenAI are hiring in Munich.",
                                                   "Anoop thinks DeepMind will open an office. The GPU shortage is real."])
        XCTAssertGreaterThanOrEqual(names["DeepMind"] ?? 0, 2)
        XCTAssertNotNil(names["OpenAI"])
        XCTAssertNotNil(names["GPU"])
        XCTAssertNil(names["Anoop"])
        XCTAssertNil(names["Munich"])
        XCTAssertNil(names["Yesterday"])
    }

    func testRelevanceKeepsOnlyCloseResults() {
        XCTAssertEqual(Relevance.keep(scores: [0.62, 0.30, 0.55, 0.49, 0.47], minimum: 0.48, limit: 4), [0, 2])
        XCTAssertEqual(Relevance.keep(scores: [0.40, 0.30], minimum: 0.48, limit: 4), [])
    }

    func testChannelFeedParsing() {
        let xml = """
        <?xml version="1.0"?><feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
        <title>Example Channel</title>
        <entry><yt:videoId>abcdefghijk</yt:videoId><title>How GPUs work</title><published>2026-11-01T10:00:00+00:00</published>
        <media:group><media:description>A clear explanation.</media:description></media:group></entry>
        <entry><yt:videoId>zyxwvutsrqp</yt:videoId><title>Quick tip #shorts</title><published>2026-11-01T10:00:00+00:00</published></entry>
        </feed>
        """
        let feed = ChannelFeedParser.parse(Data(xml.utf8))
        XCTAssertEqual(feed.channel, "Example Channel")
        XCTAssertEqual(feed.videos.map(\.id), ["abcdefghijk"])
        XCTAssertEqual(feed.videos.first?.summary, "A clear explanation.")
        XCTAssertNotNil(feed.videos.first?.published)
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

// MARK: - Reads (Nostr long-form)

final class ReadsTests: XCTestCase {
    private let pubkey = "f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9"

    /// The id relays and other clients compute for the same event (NIP-01 serialization).
    func testEventIDMatchesOtherClients() {
        let one = "0000000000000000000000000000000000000000000000000000000000000001"
        let id = NostrIdentity.eventID(pubkey: one, createdAt: 1700000000, kind: 30023,
                                       tags: [["d", "a/b"], ["title", "Ünï \"quoted\""]],
                                       content: "Line one\nTab\there / slash \\ back — “curly” 日本")
        XCTAssertEqual(Hex.string(id), "9396de54995037faa969ce45187466ee1dd2339ae1e763e120daa85cd6bd695b")
    }

    func testOnlyCorrectlySignedEventsAreValid() throws {
        let secret: [UInt8] = Array(repeating: 0, count: 31) + [3]
        let tags = [["d", "slow-essay"], ["title", "On going slowly"]]
        let hash = NostrIdentity.eventID(pubkey: pubkey, createdAt: 1793800000, kind: 30023, tags: tags, content: "Body")
        let sig = try NostrIdentity.sign(hash: hash, secret: secret)
        let event = NostrEvent(id: Hex.string(hash), pubkey: pubkey, createdAt: 1793800000, kind: 30023, tags: tags, content: "Body", sig: sig)
        XCTAssertTrue(event.isValid)
        var edited = event
        edited.content = "Other words"
        XCTAssertFalse(edited.isValid)
    }

    func testParsesRelayEvent() {
        let json: [String: Any] = ["id": "a", "pubkey": pubkey, "created_at": 1793800000, "kind": 30023,
                                   "tags": [["d", "x"], ["title", "T"]], "content": "c", "sig": "s"]
        let event = NostrEvent(json: json)
        XCTAssertEqual(event?.tag("title"), "T")
        XCTAssertNil(event?.tag("summary"))
        XCTAssertNil(NostrEvent(json: ["id": "a"]))
    }

    func testLinksAndKeys() {
        XCTAssertEqual(NostrLink.naddr(kind: 30023, pubkey: pubkey, identifier: "slow-essay"),
                       "naddr1qq98xmr0wukk2umnv9usyg8exz9qryjccvgyjdz0shuf653fk5cus3vrd7vmppsp7yfmecpklypsgqqqw4rsyz883s")
        let npub = "npub1lycg5qvjtrp3qjf5f7zl382j9x6nrjz9sdhenvyxq8c3808qxmus6gq266"
        XCTAssertEqual(NostrLink.publicKey(from: " nostr:" + npub + " "), pubkey)
        XCTAssertEqual(NostrLink.publicKey(from: pubkey.uppercased()), pubkey)
        XCTAssertNil(NostrLink.publicKey(from: "npub1lycg5qvjtrp3qjf5f7zl382j9x6nrjz9sdhenvyxq8c3808qxmus6gq267"))
        XCTAssertNil(NostrLink.publicKey(from: "example.com"))
    }

    func testEssayFromEvent() {
        let body = "# Heading\n\n" + String(repeating: "A slow sentence about attention. ", count: 60)
        func event(_ tags: [[String]], content: String = body, kind: Int = 30023) -> NostrEvent {
            NostrEvent(id: "id", pubkey: pubkey, createdAt: 1793800000, kind: kind, tags: tags, content: content, sig: "sig")
        }
        let essay = ReadArticle(event: event([["d", "slow"], ["title", " On attention "], ["published_at", "1793000000"]]), author: "user_a")
        XCTAssertEqual(essay?.title, "On attention")
        XCTAssertEqual(essay?.id, pubkey + ":slow")
        XCTAssertEqual(essay?.published, Date(timeIntervalSince1970: 1793000000))
        XCTAssertEqual(essay?.summary.hasPrefix("A slow sentence about attention."), true)
        XCTAssertEqual(essay?.link?.host, "njump.me")
        XCTAssertNil(ReadArticle(event: event([["d", "slow"]]), author: "user_a"), "no title")
        XCTAssertNil(ReadArticle(event: event([["d", "slow"], ["title", "T"]], content: "Too short."), author: "user_a"))
        XCTAssertNil(ReadArticle(event: event([["d", "slow"], ["title", "T"]], kind: 1), author: "user_a"))
    }

    func testNewestProfileNameWins() {
        func profile(_ content: String, at: Int) -> NostrEvent {
            NostrEvent(id: "p\(at)", pubkey: pubkey, createdAt: at, kind: 0, tags: [], content: content, sig: "")
        }
        let name = ReadsStore.profileName([profile(#"{"name":"old"}"#, at: 1), profile(#"{"display_name":" New Name ","name":"n"}"#, at: 2)])
        XCTAssertEqual(name, "New Name")
        XCTAssertNil(ReadsStore.profileName([profile("not json", at: 3)]))
    }

    func testMarkdownBlocks() {
        let md = """
        # Title #
        First line
        continues here.

        ![cover](https://example.com/a.png)
        > quoted
        > words
        - one
        2. two
        ```
        let x = 1
        ```
        ---
        See nostr:npub1lycg5qvjtrp3qjf5f7zl382j9x6nrjz9sdhenvyxq8c3808qxmus6gq266 <br>today.
        """
        XCTAssertEqual(ArticleMarkdown.blocks(md), [
            .heading(1, "Title"),
            .paragraph("First line continues here."),
            .quote("quoted words"),
            .bullet("one"),
            .numbered("2", "two"),
            .code("let x = 1"),
            .rule,
            .paragraph("See npub1lycg5q… today."),
        ])
        XCTAssertEqual(ArticleMarkdown.plain("## H\n\nSome **bold** [link](https://example.com) text."), "Some bold link text.")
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
}

final class ImportAndDiscoverTests: XCTestCase {
    func testImportedRecordingTitles() {
        XCTAssertEqual(AudioImport.title(for: "New Recording 12"), "")
        XCTAssertEqual(AudioImport.title(for: "Recording 3"), "")
        XCTAssertEqual(AudioImport.title(for: "Walk by the river"), "Walk by the river")
    }

    /// Sharing several memos at once used to crash after saving the first one.
    @MainActor
    func testSharingSeveralRecordingsSavesEachOnce() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let before = Set(Store.shared.journals.map(\.id))
        defer {
            for j in Store.shared.journals where !before.contains(j.id) { Store.shared.deleteJournal(j.id) }
            try? fm.removeItem(at: root)
        }
        let batch = UUID().uuidString
        func share(_ n: Int) throws {
            try Data("\(batch) \(n)".utf8).write(to: inbox.appendingPathComponent("Memo \(n).m4a"))
        }
        for n in 1...3 { try share(n) }
        XCTAssertEqual(AudioImport.save(AudioImport.waitingFiles(in: inbox)), 3)
        let added = Store.shared.journals.filter { !before.contains($0.id) }
        XCTAssertEqual(Set(added.map(\.title)), ["Memo 1", "Memo 2", "Memo 3"])
        XCTAssertEqual(AudioImport.waitingFiles(in: inbox), [])

        // Sharing one of them again adds nothing.
        try share(2)
        XCTAssertEqual(AudioImport.save(AudioImport.waitingFiles(in: inbox)), 0)
        XCTAssertEqual(AudioImport.waitingFiles(in: inbox), [])
    }

    func testUnreadComeFirstInOrder() {
        let out = DiscoverOrder.unreadFirst([1, 2, 3, 4, 5]) { $0 % 2 == 0 }
        XCTAssertEqual(out, [1, 3, 5, 2, 4])
        XCTAssertEqual(DiscoverOrder.spent(42), "42s")
        XCTAssertEqual(DiscoverOrder.spent(300), "5 min")
    }
}

final class WorksTests: XCTestCase {
    private let d0 = Date(timeIntervalSince1970: 1_000_000)
    private var d1: Date { d0.addingTimeInterval(86_400) }
    private var d2: Date { d0.addingTimeInterval(2 * 86_400) }

    func testTokensJoinBackExactly() {
        let s = "INT. SUPERMARKET – DAY\n\nA child  looks up. "
        XCTAssertEqual(BlockDiff.tokens(s).joined(), s)
    }

    func testWordsKeepTheVersionThatAddedThem() {
        let pieces = BlockDiff.attribute([
            BlockVersion(at: d0, body: "The child looks up."),
            BlockVersion(at: d1, body: "The small child looks up."),
            BlockVersion(at: d2, body: "The small child looks up. No prices anywhere."),
        ])
        XCTAssertEqual(pieces.map(\.text).joined(), "The small child looks up. No prices anywhere.")
        XCTAssertEqual(pieces.map(\.at), [d0, d1, d0, d2])
        XCTAssertEqual(pieces[1].text, "small ")
        XCTAssertEqual(pieces[3].text, "No prices anywhere.")
    }

    func testRemovedWordsDisappearAndRestStays() {
        let pieces = BlockDiff.attribute([
            BlockVersion(at: d0, body: "one two three four"),
            BlockVersion(at: d1, body: "one three four five"),
        ])
        XCTAssertEqual(pieces, [BlockDiff.Piece(text: "one three four ", at: d0), BlockDiff.Piece(text: "five", at: d1)])
    }

    func testFreshness() {
        let now = d0.addingTimeInterval(10 * 86_400)
        XCTAssertEqual(Freshness.of(now.addingTimeInterval(-3600), now: now), .today)
        XCTAssertEqual(Freshness.of(now.addingTimeInterval(-2 * 86_400), now: now), .recent)
        XCTAssertEqual(Freshness.of(now.addingTimeInterval(-5 * 86_400), now: now), .older)
        XCTAssertEqual(Freshness.of(now.addingTimeInterval(-5 * 86_400), now: now, since: now.addingTimeInterval(-6 * 86_400)), .today)
    }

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

    func testWorkCoverAndAgentRun() {
        let ok = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300"><rect width="4" height="3"/></svg>"#
        var row: [String: Any] = ["id": "w1", "title": "Script", "kind": "script", "cover": ok,
                                  "created_at": "2026-12-19T10:00:00Z", "updated_at": "2026-12-20T10:00:00Z"]
        XCTAssertEqual(WorksStore.work(from: row)?.cover, ok)
        row["cover"] = #"<svg><image href="https://example.com/a.png"/></svg>"#
        XCTAssertNil(WorksStore.work(from: row)?.cover)

        let good = WorksStore.run(from: ["id": "r1", "started_at": "2026-12-20T10:00:00Z", "summary": "Made 2 blocks",
                                         "session_url": "https://claude.ai/code/session_abc12345"])
        XCTAssertEqual(good?.summary, "Made 2 blocks")
        XCTAssertNotNil(good?.safeSessionURL)
        let bad = WorksStore.run(from: ["id": "r2", "started_at": "2026-12-20T10:00:00Z",
                                        "session_url": "https://example.com/session_abc12345"])
        XCTAssertNil(bad?.safeSessionURL)
    }
}
