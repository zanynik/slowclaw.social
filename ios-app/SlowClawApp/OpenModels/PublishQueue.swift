import Foundation
import Network
import UIKit

/// One tap on Publish, until the piece is public or something stops it.
struct PublishJob: Codable, Identifiable {
    enum Stop: Codable, Equatable {
        /// The piece tells something private. The person decides.
        case care(String)
        /// The server read it and said no.
        case refused(String)
        /// It cannot go on by itself.
        case failed(String)
    }

    var id = UUID()
    /// As it was at the tap: nothing else is sent.
    var block: Block
    /// Only from someone without a public page.
    var name: String?
    var about: PublishPrompt.About?
    /// The person read the warning and wants it public all the same.
    var accepted = false
    var tries = 0
    /// Not again before this.
    var after: Date?
    var stop: Stop?
    /// The person was told why it stopped.
    var told = false

    /// Is what the person saw at the tap still what the piece says? A picture that arrived later does not count, because it is not sent.
    static func same(_ tapped: Block, _ now: Block) -> Bool {
        tapped.title == now.title && tapped.body == now.body && tapped.caption == now.caption && tapped.slides == now.slides && tapped.clip == now.clip
            && (tapped.svg == nil || tapped.svg == now.svg)
            // The upload of a voice clip fills in its video.
            && (tapped.clip != nil || tapped.video == now.video)
    }

    /// What is read before it becomes public, in the order in which `commons_publish_now` compares it.
    static func words(_ b: Block, title: String, about: PublishPrompt.About) -> [String] {
        [title, b.body, b.svg ?? "", (b.slides ?? []).joined(), b.caption, about.summary] + about.subjects
    }

    /// The same for a piece made on this iPhone (`commons_publish_mine`).
    static func ownWords(_ b: Block, title: String, about: PublishPrompt.About) -> [String] {
        [title, b.body, b.svg ?? ""] + (b.isSlideshow ? [(b.slides ?? []).joined()] : []) + [about.summary] + about.subjects
    }

    /// Why an error ends it, or nil when it is worth another try.
    static func stop(for error: Error, tries: Int) -> Stop? {
        if let halt = error as? Halt { return halt.stop }
        if let problem = error as? OpenModel.Problem, problem.waits { return .failed(problem.message) }
        if let cloud = error as? CloudSync.CloudError {
            let code = cloud.code ?? cloud.message
            if code == CloudSync.CloudError.refused { return .refused(cloud.message) }
            if ["NOT_INVITED", "NAME_MISSING", "NAME_INVALID", "HELD", "TOO_MANY", "BANNED", "INVALID", "PICTURE_REFUSED"].contains(code) { return .failed(PublishPrompt.explain(code)) }
        }
        guard tries >= 5 else { return nil }
        return .failed(PublishPrompt.explain((error as? CloudSync.CloudError)?.code ?? error.localizedDescription))
    }

    /// Seconds until the next try.
    static func pause(after tries: Int) -> TimeInterval { [10, 30, 60, 120][min(max(tries, 1), 4) - 1] }

    struct Halt: Error { var stop: Stop }
}

/// Publishes in the background after one tap. The open model writes the line beside the piece and looks for private details, then
/// `commons-check` on the server reads the exact words. Nothing is public before both are done. What is waiting is kept in a file, so it
/// goes on after the app was closed or the iPhone was offline.
@MainActor
final class PublishQueue: ObservableObject {
    static let shared = PublishQueue()

    @Published private(set) var jobs: [PublishJob] { didSet { save() } }
    @Published private(set) var online = true
    private var worker: Task<Void, Never>?
    private var step: (job: UUID, task: Task<Void, Error>)?
    private var timer: Task<Void, Never>?
    private let monitor = NWPathMonitor()

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("SlowClaw", isDirectory: true).appendingPathComponent("publishing.json")
    }

    private init() {
        jobs = (try? Data(contentsOf: Self.fileURL)).flatMap { try? JSONDecoder().decode([PublishJob].self, from: $0) } ?? []
        monitor.pathUpdateHandler = { path in
            let there = path.status != .unsatisfied
            Task { @MainActor in
                let queue = PublishQueue.shared
                guard queue.online != there else { return }
                queue.online = there
                if there { queue.resume() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "slowclaw.publish.network"))
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(jobs) else { return }
        try? FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - What the cards ask

    /// The tap that is still open for a piece. One that stopped says nothing about a piece that changed since.
    func job(for b: Block) -> PublishJob? {
        jobs.first { $0.block.id == b.id && ($0.stop == nil || PublishJob.same($0.block, b)) }
    }

    /// Stopped, and the person does not know yet.
    var untold: PublishJob? { jobs.first { Self.interrupts($0.stop) && !$0.told } }

    /// Only something private or not allowed comes as a pop-up. What failed stands on its card, with "Try again".
    nonisolated static func interrupts(_ stop: PublishJob.Stop?) -> Bool {
        switch stop {
        case .care, .refused: return true
        case .failed, nil: return false
        }
    }

    // MARK: - What the person does

    func publish(_ b: Block, name: String? = nil) {
        takeBack(b.id)
        jobs.append(PublishJob(block: b, name: name))
        kick()
    }

    /// Not public, or not again: the tap no longer counts. What was sent in this very moment can still be taken out of the commons.
    func takeBack(_ blockID: String) {
        guard let job = jobs.first(where: { $0.block.id == blockID }) else { return }
        if step?.job == job.id { step?.task.cancel() }
        jobs.removeAll { $0.block.id == blockID }
    }

    /// Public all the same, or another try.
    func goOn(_ job: PublishJob) {
        change(job.id) {
            if case .care = $0.stop { $0.accepted = true }
            $0.stop = nil
            $0.told = false
            $0.tries = 0
            $0.after = nil
        }
        kick()
    }

    func told(_ job: PublishJob) { change(job.id) { $0.told = true } }

    /// Signed out: nobody is there to publish.
    func clear() {
        step?.task.cancel()
        jobs = []
    }

    // MARK: - Work

    /// The app was opened, or the iPhone is online again.
    func resume() {
        for job in jobs where job.after != nil { change(job.id) { $0.after = nil } }
        kick()
    }

    /// When iOS wakes the app for a moment. A voice clip waits, because its video cannot be made then.
    func workInBackground() async {
        resume()
        let work = worker
        await withTaskCancellationHandler { _ = await work?.value } onCancel: {
            Task { @MainActor in
                work?.cancel()
                self.step?.task.cancel()
            }
        }
    }

    private func next() -> PublishJob? {
        guard online, CloudSync.shared.signedIn else { return nil }
        let ready = jobs.filter { $0.stop == nil && ($0.after ?? .distantPast) <= Date() }
        // The video of a clip can take a while, so clips go last.
        return ready.first { $0.block.clip == nil } ?? (UIApplication.shared.applicationState == .background ? nil : ready.first)
    }

    private func kick() {
        guard worker == nil, next() != nil else { return wakeLater() }
        worker = Task {
            // iOS gives a moment to finish when the app is left.
            await OpenWriter.shared.holdingTheApp {
                while !Task.isCancelled, let job = self.next() { await self.run(job) }
            }
            worker = nil
            wakeLater()
        }
    }

    private func wakeLater() {
        timer?.cancel()
        guard worker == nil, online, let at = jobs.filter({ $0.stop == nil }).compactMap(\.after).filter({ $0 > Date() }).min() else { return }
        timer = Task {
            try? await Task.sleep(for: .seconds(max(1, at.timeIntervalSinceNow + 0.5)))
            if !Task.isCancelled { kick() }
        }
    }

    private func run(_ job: PublishJob) async {
        let task = Task { try await send(job.id) }
        step = (job.id, task)
        let result = await task.result
        step = nil
        switch result {
        case .success:
            jobs.removeAll { $0.id == job.id }
            // Brings the public name and what the server noted.
            Task { await CloudSync.shared.sync() }
        case .failure(let error):
            // Stopped by the person, or by iOS, which is no failed try. Losing the connection is none either.
            guard !task.isCancelled, online else { return change(job.id) { $0.after = Date().addingTimeInterval(5) } }
            // The works agent changed it since this iPhone last looked. The next try sees the new words.
            if (error as? CloudSync.CloudError)?.message == "NOT_CHECKED" { await CloudSync.shared.sync() }
            change(job.id) {
                $0.tries += 1
                $0.after = Date().addingTimeInterval(PublishJob.pause(after: $0.tries))
                $0.stop = PublishJob.stop(for: error, tries: $0.tries)
            }
        }
    }

    private func change(_ id: UUID, _ mutate: (inout PublishJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[i])
    }

    /// The job and its piece as it is now. Throws when the tap no longer counts.
    private func current(_ id: UUID) throws -> (job: PublishJob, now: Block) {
        try Task.checkCancellation()
        guard let job = jobs.first(where: { $0.id == id }) else { throw CancellationError() }
        guard let now = WorksStore.shared.blocks.first(where: { $0.id == job.block.id && !$0.deleted }) else {
            jobs.removeAll { $0.id == id }
            throw CancellationError()
        }
        guard PublishJob.same(job.block, now) else {
            // A second yes is about the new words, which have to be read first.
            change(id) { $0.block = now; $0.about = nil; $0.accepted = false }
            throw PublishJob.Halt(stop: .failed("It changed after you tapped Publish. Look at it once more."))
        }
        return (job, now)
    }

    private func send(_ id: UUID) async throws {
        let works = WorksStore.shared, cloud = CloudSync.shared
        let about = try await read(id)
        let job = try current(id).job
        if !about.care.isEmpty, !job.accepted { throw PublishJob.Halt(stop: .care(about.care)) }

        // Made first, because what the server read counts for an hour.
        var film: URL?
        if job.block.clip != nil {
            do { film = try await VoiceClipStore.shared.finished(job.block).video } catch {
                if Task.isCancelled { throw CancellationError() }
                throw PublishJob.Halt(stop: .failed(error.localizedDescription))
            }
            _ = try current(id)
        }
        if let name = job.name, works.authorID == nil { try await PublicName.set(name) }

        let started = Date()
        // The server publishes its own copy of a piece of the works agent, and this one of a piece made here.
        let block = try job.block.isOpen ? current(id).job.block : current(id).now
        let kind = OpenKind(workID: block.workID)
        guard !block.isOpen || kind != nil else { throw PublishJob.Halt(stop: .failed(PublishPrompt.explain("INVALID"))) }
        let own = block.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = block.isOpen ? (block.title.isEmpty ? "Untitled" : block.title) : own.isEmpty ? works.work(block.workID)?.title ?? "" : block.title
        let book = block.isOpen ? nil : works.placement(of: block)?.work
        // The same words as below: the server compares them. A book made on this iPhone is checked when it goes out (`BookShelf`).
        try await cloud.check([block.isOpen ? PublishJob.ownWords(block, title: title, about: about) : PublishJob.words(block, title: title, about: about)]
            + (book.map { [[$0.title, $0.summary, $0.cover ?? ""]] } ?? []))
        _ = try current(id)
        // The commons only takes painted pictures that are there already.
        if block.isOpen {
            // Of a film only the first picture goes along, as its cover.
            let shown = block.isSlideshow ? block.pictures : Array(block.pictures.prefix(1))
            for name in Set(shown.flatMap { MadeFiles.names(in: $0) }) {
                guard let picture = MadeFiles.data(name, .picture) else { throw PublishJob.Halt(stop: .failed(PublishPrompt.explain("NO_PICTURE"))) }
                try await cloud.uploadPicture(picture, name: name)
            }
            _ = try current(id)
        }
        if let film {
            _ = try await cloud.uploadClip(block: block.id, file: film)
            _ = try current(id)
        }
        let answer: Any?
        if block.isOpen {
            var mine: [String: Any] = [
                "p_block": block.id, "p_kind": kind?.workKind ?? "", "p_title": title, "p_body": block.body,
                "p_svg": block.svg.map { $0 as Any } ?? NSNull(), "p_summary": about.summary, "p_ideas": about.subjects,
            ]
            if block.isSlideshow { mine["p_slides"] = block.slides }
            answer = try await cloud.value("commons_publish_mine", mine)
        } else {
            answer = try await cloud.value("commons_publish_now", ["p_block": block.id, "p_summary": about.summary, "p_ideas": about.subjects])
        }
        guard let piece = answer as? String else { throw CloudSync.CloudError(message: "It was not published. Try again later.") }
        // A change made during the last moments still gets its Update button.
        works.published(block.id, as: piece, at: started)
    }

    /// The line and the subjects that stand beside it, and what in it is private.
    private func read(_ id: UUID) async throws -> PublishPrompt.About {
        let (job, _) = try current(id)
        if let about = job.about { return about }
        let b = job.block
        // What is written in the pictures of a scene is not in its text.
        let drawn = b.isSlideshow && !WorksStore.shared.isCard(b) ? b.pictures.map(SVGCheck.words).filter { !$0.isEmpty } : []
        let pictured = drawn.isEmpty ? "" : "\n\nWords in its pictures:\n" + drawn.joined(separator: "\n")
        let reply = try await OpenModel.ask(rules: PublishPrompt.rules, material: "<piece>\n\(b.title)\n\n\(b.body)\(pictured)\n</piece>", effort: "low")
        guard let about = PublishPrompt.about(reply) else { throw OpenModel.Problem(message: "The open model's answer could not be read.") }
        change(id) { $0.about = about }
        return about
    }
}

/// The name on everything someone publishes.
@MainActor
enum PublicName {
    static let key = "slowclaw.commons.name"
    /// The last one that was accepted on this iPhone.
    static var saved: String { UserDefaults.standard.string(forKey: key) ?? "" }
    nonisolated static func clean(_ name: String) -> String { name.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    static func set(_ name: String) async throws {
        let name = clean(name)
        do { try await CloudSync.shared.check([[name]]) } catch let error as CloudSync.CloudError where error.code == CloudSync.CloudError.refused {
            throw PublishJob.Halt(stop: .failed("The name \"\(name)\" cannot be used. Choose another one."))
        }
        guard let page = try await CloudSync.shared.value("commons_set_name", ["p_name": name]) as? String else {
            throw CloudSync.CloudError(message: "The name was not saved. Try again.")
        }
        UserDefaults.standard.set(name, forKey: key)
        WorksStore.shared.authorID = page
    }
}
