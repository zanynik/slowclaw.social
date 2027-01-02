#if DEBUG
import Foundation

/// Made-up content for the App Store screenshots (`.github/workflows/screenshots.yml`). Only in debug builds, and only with
/// the launch argument `-sample <tab>`, on an empty app.
@MainActor
enum SampleData {
    static var tab: AppTab? {
        switch UserDefaults.standard.string(forKey: "sample") {
        case "journal", "settings": return .journal
        case "feed", "piece", "slides": return .feed
        case "projects": return .projects
        case "discover": return .discover
        default: return nil
        }
    }

    /// For a picture of Settings.
    static var opensSettings: Bool { UserDefaults.standard.string(forKey: "sample") == "settings" }

    static func loadIfAsked() {
        guard tab != nil, Store.shared.visibleJournals.isEmpty else { return }
        let start = Calendar.current.startOfDay(for: Date())
        func at(_ day: Int, _ hour: Double) -> Date { start.addingTimeInterval(Double(day) * 86_400 + hour * 3600) }

        for (id, title, body, when) in [
            ("s1", "The bench by the canal", "I sat on the bench by the canal again today. Nobody has to buy anything to sit there. I think that is why people talk to each other on it. A man told me about his pigeons for half an hour and I forgot to look at my phone.", at(0, 7.4)),
            ("s2", "What if the street had a table", "Idea on the way home: one long table on our street, every first Sunday. Bring one thing you cooked and one question. Ask Mira about folding tables, and find out whether we need a permit.", at(-1, 18.2)),
            ("s3", "Learning to draw badly", "Drew for twenty minutes without erasing. The lines are crooked and I like them. Maybe the point is not to get better but to look longer.", at(-1, 8.1)),
            ("s4", "Walking without a destination", "I left without a plan and turned left at every corner. I found a courtyard with a fig tree that I had passed for six years.", at(-3, 19.5)),
            ("s5", "Letter to my younger self", "You will want to hurry. Slow things were the ones that stayed.", at(-4, 21.0)),
        ] {
            Store.shared.applyRemote(journal: Journal(id: id, title: title, body: body, transcript: nil, audioPath: nil, moreAudio: nil, createdAt: when,
                                                      updatedAt: when, status: .ready, organized: true, deleted: false, dirty: false))
        }
        for (i, text) in ["Ask Mira about folding tables", "Find out whether a street table needs a permit", "Buy a softer pencil"].enumerated() {
            Store.shared.applyRemote(item: SpaceItem(id: "t\(i)", spaceID: "", journalID: i == 2 ? "s3" : "s2", kind: .todo, text: text, done: false,
                                                     createdAt: at(-1, 18), updatedAt: at(-1, 18), deleted: false, dirty: false))
        }

        let atlas = AtlasStore.shared
        atlas.applyRemote(domain: AtlasDomain(id: "d1", title: "Living together", description: "", sortOrder: 0, createdAt: at(-9, 9), updatedAt: at(-9, 9), deleted: false, dirty: false))
        for (id, title, summary) in [("bench", "Places that ask for nothing", "Where nobody has to buy anything, people start to talk."),
                                     ("table", "A table on the street", "One long table, every first Sunday."),
                                     ("slow", "Looking longer", "Slowness as a way of seeing.")] {
            atlas.applyRemote(page: AtlasPage(id: id, domainID: "d1", parentID: nil, title: title, kind: "idea", status: .exploring, summary: summary, links: [],
                                              createdAt: at(-9, 9), updatedAt: at(0, 8), deleted: false, dirty: false))
        }

        func add(_ kind: OpenKind, _ idea: String, _ title: String, _ body: String, _ svg: String?, from journal: String, _ when: Date) {
            WorksStore.shared.saveOpen(Block(id: Block.openPrefix + "sample-" + title.prefix(6).lowercased(), workID: kind.workID(idea: idea), parentID: nil, position: 0, title: title,
                stage: svg == nil ? .text : .image, body: body, revisedAt: when, history: [], image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil,
                journalIDs: [journal], createdAt: when, updatedAt: when, deleted: false, svg: svg), kind: kind, idea: idea)
        }
        let cardFirst = UserDefaults.standard.string(forKey: "sample") != "piece"
        add(.card, "slow", "Slow things", "Slow things were the ones that stayed.", OpenCard.svg("Slow things were the ones that stayed.", mood: .warm, seed: "sample"), from: "s5", at(0, cardFirst ? 9 : 5))
        // Told in slides: the card, and two more after it.
        if UserDefaults.standard.string(forKey: "sample") == "slides" {
            let lines = ["Slow things were the ones that stayed.", "The fast ones waved from the train.", "What are you still walking beside?"]
            let all = lines.compactMap { OpenCard.svg($0, mood: .warm, seed: "sample") }
            WorksStore.shared.saveOpen(Block(id: Block.openPrefix + "sample-slides", workID: OpenKind.card.workID(idea: "slow"), parentID: nil, position: 0, title: "Slow things",
                stage: .image, body: lines.joined(separator: "\n\n"), revisedAt: at(0, 10), history: [], image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil,
                journalIDs: ["s5"], createdAt: at(0, 10), updatedAt: at(0, 10), deleted: false, svg: all.first, slides: Array(all.dropFirst())), kind: .card, idea: "slow")
        }
        add(.piece, "bench", "A bench is a small country",
            "A bench by the canal has no menu and no closing time. You sit down, and after a while the stranger beside you stops being one. Perhaps that is all a town needs: more places that ask for nothing.", bench, from: "s1", at(0, 8))
        add(.post, "table", "One table, one question", "First Sunday of the month. One long table in the middle of our street. Bring something you cooked and one question you cannot answer alone.", table, from: "s2", at(-1, 20))
        add(.piece, "slow", "Twenty minutes without erasing", "The lines are crooked, and I like them. Drawing badly is a way to look longer.", nil, from: "s3", at(-1, 9))

        func find(_ n: Int, _ role: FindRole, _ idea: String, _ title: String, _ source: String, _ format: FindFormat, _ minutes: Int, _ gist: String, _ why: String, _ question: String) -> Find {
            Find(id: "f\(n)", role: role, pageIDs: [idea], title: title, url: "https://example.com/\(n)", source: source, author: source, format: format, minutes: minutes, publishedOn: nil,
                 gist: gist, why: why, question: question, rank: n, createdAt: at(0, 9), updatedAt: at(0, 9), deleted: false, svg: n == 1 ? bench : n == 2 ? table : nil)
        }
        DiscoverStore.shared.addOpen([
            find(1, .extend, "bench", "What people do when a square has chairs", "City Notes", .essay, 9, "A year of watching one square before and after loose chairs were put out.", "You wrote that people talk on the bench because nothing is sold there. This looks at the same thing with numbers.", "Would your bench work as well if it could be moved?"),
            find(2, .gap, "table", "How a street closes for one afternoon", "Neighbour Handbook", .article, 6, "Permits, insurance and who to ask first, step by step.", "Your table on the street still has an open question about the permit.", "Who on your street would say yes first?"),
            find(3, .challenge, "slow", "In praise of speed", "The Counterpoint", .podcast, 24, "A surgeon and a pianist on what only becomes possible when you are fast.", "You trust slowness a lot lately. Here is a good case against it.", "When did hurrying help you?"),
        ], run: DiscoverRun(id: "r1", startedAt: at(0, 9), summary: "", searches: ["loose chairs public squares study", "street party permit how to"]))
    }

    private static let bench = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 540"><defs><linearGradient id="s" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#f7c59f"/><stop offset="1" stop-color="#fbe8d0"/></linearGradient><linearGradient id="w" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#7fb0ae"/><stop offset="1" stop-color="#3f7678"/></linearGradient></defs><rect width="960" height="540" fill="url(#s)"/><circle cx="700" cy="170" r="58" fill="#ef7f4d"/><path d="M0 270 L70 270 L70 200 L120 170 L170 200 L170 250 L230 250 L230 180 L300 180 L300 262 L380 262 L380 214 L430 186 L480 214 L480 270 L600 270 L600 230 L690 230 L690 270 L960 270 V300 H0Z" fill="#c98d73"/><rect y="292" width="960" height="110" fill="url(#w)"/><g stroke="#cfe3dd" stroke-width="4" stroke-linecap="round" opacity=".6"><path d="M640 320H770M670 342H740M120 330H230M300 368H420M560 378H650"/></g><path d="M0 392 H960 V540 H0Z" fill="#54664a"/><path d="M0 392 H960 V408 H0Z" fill="#78875e"/><rect x="178" y="160" width="20" height="262" rx="8" fill="#4d3a30"/><circle cx="188" cy="130" r="92" fill="#6f8650"/><circle cx="120" cy="172" r="58" fill="#7f9759"/><circle cx="256" cy="168" r="62" fill="#5e7546"/><g fill="#8a4f31"><rect x="340" y="386" width="300" height="16" rx="6"/><rect x="340" y="340" width="300" height="12" rx="6"/><rect x="340" y="362" width="300" height="12" rx="6"/><rect x="360" y="336" width="12" height="120" rx="4"/><rect x="608" y="336" width="12" height="120" rx="4"/></g><g><circle cx="430" cy="290" r="22" fill="#5a3b2c"/><path d="M400 388 Q398 318 430 316 Q464 318 462 388Z" fill="#dd6b46"/><path d="M412 388 h44 v66 h-14 v-50 h-14 v50 h-16Z" fill="#2f3f4a"/><circle cx="546" cy="286" r="22" fill="#e9c7a4"/><path d="M526 278 Q546 252 568 280Z" fill="#44545c"/><path d="M516 388 Q514 314 546 312 Q580 314 578 388Z" fill="#e2b04c"/><path d="M524 388 h44 v66 h-14 v-50 h-14 v50 h-16Z" fill="#6b4a3a"/></g><g fill="#e8ece6"><ellipse cx="724" cy="462" rx="18" ry="11"/><circle cx="740" cy="450" r="7"/><ellipse cx="790" cy="484" rx="18" ry="11"/><circle cx="774" cy="472" r="7"/></g></svg>
    """

    private static let table = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 540"><rect width="960" height="540" fill="#24344d"/><circle cx="780" cy="100" r="42" fill="#f6e3b4"/><g fill="#35496a"><rect x="0" y="130" width="190" height="290"/><rect x="205" y="90" width="170" height="330"/><rect x="600" y="110" width="160" height="310"/><rect x="775" y="160" width="185" height="260"/></g><g fill="#f4c15d"><rect x="40" y="180" width="34" height="46" rx="4"/><rect x="110" y="180" width="34" height="46" rx="4"/><rect x="240" y="140" width="34" height="46" rx="4"/><rect x="300" y="220" width="34" height="46" rx="4"/><rect x="636" y="160" width="34" height="46" rx="4"/><rect x="694" y="240" width="34" height="46" rx="4"/><rect x="820" y="210" width="34" height="46" rx="4"/></g><path d="M0 400 H960 V540 H0Z" fill="#1a2639"/><path d="M190 150 Q480 260 775 170" stroke="#8fa3c4" stroke-width="4" fill="none"/><g fill="#ffd98a"><circle cx="270" cy="181" r="12"/><circle cx="370" cy="206" r="12"/><circle cx="480" cy="215" r="12"/><circle cx="590" cy="206" r="12"/><circle cx="690" cy="189" r="12"/></g><g><circle cx="230" cy="322" r="24" fill="#d9a27e"/><path d="M192 420 Q194 350 230 350 Q266 350 268 420Z" fill="#e0704c"/><circle cx="360" cy="316" r="24" fill="#6a4433"/><path d="M322 420 Q324 344 360 344 Q396 344 398 420Z" fill="#7fae8d"/><circle cx="490" cy="322" r="24" fill="#f0cba6"/><path d="M452 420 Q454 350 490 350 Q526 350 528 420Z" fill="#e7b84f"/><circle cx="620" cy="316" r="24" fill="#a26b4b"/><path d="M582 420 Q584 344 620 344 Q656 344 658 420Z" fill="#b87aa5"/><circle cx="740" cy="322" r="24" fill="#4f3428"/><path d="M702 420 Q704 350 740 350 Q776 350 778 420Z" fill="#6aa0c4"/></g><rect x="130" y="398" width="700" height="30" rx="8" fill="#f3e6d2"/><path d="M130 420 H830 V446 Q480 462 130 446Z" fill="#dcc7a6"/><g fill="#c9583a"><ellipse cx="290" cy="396" rx="36" ry="11"/><ellipse cx="560" cy="396" rx="42" ry="11"/></g><g fill="#fff"><ellipse cx="420" cy="396" rx="26" ry="8"/><ellipse cx="690" cy="396" rx="26" ry="8"/></g><rect x="180" y="446" width="14" height="70" fill="#a98d67"/><rect x="766" y="446" width="14" height="70" fill="#a98d67"/></svg>
    """
}
#endif
