import AVKit
import CryptoKit
import SwiftUI

/// Makes the clips the agent picked and keeps them in the caches folder: iOS may clear it, and the
/// clip is then made again from the recording. First come the cut and mixed sound, which takes a
/// moment and is enough to play the clip on this phone. The video for sharing and publishing follows.
@MainActor
final class VoiceClipStore: ObservableObject {
    static let shared = VoiceClipStore()

    enum State: Equatable {
        case waiting, making(Double), ready(ClipRenderer.Files), failed(String)
    }

    /// By `key(for:)`, so that a changed passage, mood or title is a new clip.
    @Published private(set) var states: [String: State] = [:]
    /// Clips that can be played already, whether or not their video is made.
    @Published private(set) var previews: [String: Preview] = [:]
    struct Preview { var score: ClipScore, sound: URL, still: UIImage? }

    private var queue: [Block] = []
    private var worker: Task<Void, Never>?
    /// Clips whose sound is ready and whose video is still to be made.
    private var films: [Block] = []
    private var filmer: Task<Void, Never>?

    /// Raise this when the look or sound changes, so that existing clips are made again.
    private static let version = 2

    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("VoiceClips", isDirectory: true)
    }

    /// One folder per entry, so that deleting an entry can take its clips along.
    private static func folder(journal id: String) -> URL { folder.appendingPathComponent(hash(id), isDirectory: true) }

    private static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func key(for b: Block) -> String? {
        guard let clip = b.clip else { return nil }
        // Clips without pictures keep the key they had. "2": those with pictures are made again, because lines of their words were missing.
        return hash(([String(version), b.id, b.title, clip.journalID, clip.mood.rawValue] + clip.quotes + b.pictures + (b.pictures.isEmpty ? [] : (clip.cues ?? []) + ["2"]) + (clip.spoken ?? [])).joined(separator: "\u{1F}"))
    }

    func state(of b: Block) -> State? { Self.key(for: b).flatMap { states[$0] } }

    /// The finished files of a block's clip.
    func files(for b: Block) -> ClipRenderer.Files? {
        if case .ready(let files) = state(of: b) { return files }
        return nil
    }

    // MARK: - Publishing

    /// Blocks whose clip is on its way up.
    @Published private(set) var publishing: Set<String> = []
    @Published var publishProblem: (block: String, message: String)?
    /// Clips sent since the app was opened, for the moment before the next sync brings `video`.
    private var uploaded: Set<String> = []

    /// False for a clip that was changed, or approved elsewhere, and still has to be uploaded.
    func isUploaded(_ b: Block) -> Bool {
        b.clip == nil || b.video != nil || Self.key(for: b).map(uploaded.contains) == true
    }

    /// The only way a clip leaves this phone besides the share sheet: the owner tapped Publish.
    func publish(_ b: Block) {
        guard let key = Self.key(for: b), !publishing.contains(b.id) else { return }
        publishing.insert(b.id)
        Task {
            defer { publishing.remove(b.id) }
            do {
                let files = try await finished(b)
                try await WorksStore.shared.publishClip(b, file: files.video)
                uploaded.insert(key)
            } catch { publishProblem = (b.id, error.localizedDescription) }
        }
    }

    func preview(of b: Block) -> Preview? { Self.key(for: b).flatMap { previews[$0] } }

    /// The clip can be played, so it can also be shared or published: those wait for the video.
    func isPlayable(_ b: Block) -> Bool { files(for: b) != nil || preview(of: b) != nil }

    /// The video, as soon as it is made. It goes ahead of other clips.
    func finished(_ b: Block) async throws -> ClipRenderer.Files {
        guard let key = Self.key(for: b) else { throw ClipRenderer.Problem.video }
        prepare(b, again: true)
        if let i = films.firstIndex(where: { Self.key(for: $0) == key }) { films.insert(films.remove(at: i), at: 0) }
        while true {
            switch states[key] {
            case .ready(let files): return files
            case .failed(let message): throw CloudSync.CloudError(message: message)
            // It stopped because the app was left.
            case nil: if UIApplication.shared.applicationState == .active { prepare(b) }
            case .waiting, .making: break
            }
            try await Task.sleep(for: .seconds(0.2))
        }
    }

    /// Makes the newest clips ahead of time, so that they are ready when the Feed is opened.
    func prepareNewest() {
        for b in WorksStore.shared.feed.filter({ $0.clip != nil }).prefix(3) { prepare(b) }
    }

    func prepare(_ b: Block, again: Bool = false) {
        guard let key = Self.key(for: b), let clip = b.clip else { return }
        switch states[key] {
        case .waiting, .making: return
        case .ready(let files) where FileManager.default.fileExists(atPath: files.video.path): return
        case .failed where !again: return
        default: break
        }
        let files = Self.files(b, clip: clip, key: key)
        if FileManager.default.fileExists(atPath: files.video.path) {
            states[key] = .ready(files)
            // Left from playing it before the video was there.
            if previews[key] == nil { try? FileManager.default.removeItem(at: Self.soundFolder(clip, key: key)) }
            return
        }
        states[key] = .waiting
        if let preview = previews[key], FileManager.default.fileExists(atPath: preview.sound.path) { film(b); return }
        queue.append(b)
        guard worker == nil else { return }
        worker = Task {
            while !queue.isEmpty { await compose(queue.removeFirst()) }
            worker = nil
        }
    }

    private func film(_ b: Block) {
        films.append(b)
        guard filmer == nil else { return }
        filmer = Task {
            while !films.isEmpty { await make(films.removeFirst()) }
            filmer = nil
        }
    }

    /// The clips of a deleted entry hold its audio, so they go too.
    func journalDeleted(_ id: String) {
        queue.removeAll { $0.clip?.journalID == id }
        films.removeAll { $0.clip?.journalID == id }
        try? FileManager.default.removeItem(at: Self.folder(journal: id))
        for b in WorksStore.shared.blocks where b.clip?.journalID == id { if let key = Self.key(for: b) { states[key] = nil; previews[key] = nil } }
    }

    private static func soundFolder(_ clip: ClipSpec, key: String) -> URL {
        folder(journal: clip.journalID).appendingPathComponent(key + "-sound", isDirectory: true)
    }

    private static func files(_ b: Block, clip: ClipSpec, key: String) -> ClipRenderer.Files {
        let folder = folder(journal: clip.journalID).appendingPathComponent(key, isDirectory: true)
        let name = fileName(b.title)
        return .init(video: folder.appendingPathComponent(name + ".mp4"),
                     still: folder.appendingPathComponent("still.jpg"))
    }

    /// The title as a file name, because that is what other apps show.
    nonisolated static func fileName(_ title: String) -> String {
        let clean = title.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -")).inverted).joined()
            .split(separator: " ").joined(separator: " ")
        return clean.isEmpty ? "Voice clip" : String(clean.prefix(60))
    }

    /// Finds the words, cuts and mixes. After this the clip can be played.
    private func compose(_ b: Block) async {
        guard let key = Self.key(for: b), let clip = b.clip else { return }
        let recordings = clip.spoken == nil ? Self.recordings(of: Store.shared.journal(clip.journalID)) : []
        let lines = (clip.spoken ?? []).compactMap { MadeFiles.url($0, .voice) }
        guard clip.spoken != nil || !recordings.isEmpty else { states[key] = .failed("The recording for this clip is not on this iPhone."); return }
        guard clip.spoken == nil || lines.count == clip.quotes.count else { states[key] = .failed("The voice of this clip is not on this iPhone."); return }
        states[key] = .making(0)
        let title = b.title, folder = Self.soundFolder(clip, key: key)
        do {
            var slides: ClipSlides?
            if !b.pictures.isEmpty {
                slides = ClipSlides(images: try await Self.images(b.pictures), cues: clip.cues ?? [])
            }
            let drawn = slides
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let sound = folder.appendingPathComponent("sound.m4a")
            let preview = try await Task.detached(priority: .userInitiated) {
                let score = try await clip.spoken != nil ? ClipRenderer.tell(clip, title: title, lines: lines, sound: sound, slides: drawn)
                    : Self.score(clip, title: title, recordings: recordings, sound: sound, slides: drawn)
                return Preview(score: score, sound: sound, still: score.still(scale: ClipPicture.screenScale))
            }.value
            // The entry may have been deleted meanwhile.
            guard let j = Store.shared.journal(clip.journalID), !j.deleted else {
                try? FileManager.default.removeItem(at: Self.folder(journal: clip.journalID))
                states[key] = nil
                return
            }
            previews[key] = preview
            states[key] = .waiting
            film(b)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            states[key] = UIApplication.shared.applicationState == .active ? .failed(error.localizedDescription) : nil
        }
    }

    /// Draws the video of a clip that can already be played.
    private func make(_ b: Block) async {
        guard let key = Self.key(for: b), let clip = b.clip, let preview = previews[key] else { return }
        // iOS stops video encoding in the background; the card asks again when it is next seen.
        guard UIApplication.shared.applicationState != .background else { states[key] = nil; return }
        states[key] = .making(0)
        let files = Self.files(b, clip: clip, key: key)
        // Render beside the final place and move it over when done, so a stopped one is never played.
        let done = files.video.deletingLastPathComponent()
        let work = done.deletingLastPathComponent().appendingPathComponent(key + "-making", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try? FileManager.default.removeItem(at: work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let name = files.video.deletingPathExtension().lastPathComponent
            try await Task.detached(priority: .userInitiated) {
                _ = try await ClipRenderer.film(preview.score, sound: preview.sound, folder: work, name: name) { done in
                    Task { @MainActor in
                        if case .making = VoiceClipStore.shared.states[key] { VoiceClipStore.shared.states[key] = .making(done) }
                    }
                }
            }.value
            guard let j = Store.shared.journal(clip.journalID), !j.deleted else { states[key] = nil; return }
            try? FileManager.default.removeItem(at: done)
            try FileManager.default.moveItem(at: work, to: done)
            states[key] = .ready(files)
        } catch {
            states[key] = UIApplication.shared.applicationState == .active ? .failed(error.localizedDescription) : nil
        }
    }

    private static func images(_ pictures: [String]) async throws -> [UIImage] {
        var images: [UIImage] = []
        for svg in pictures {
            guard let image = await SVGRaster.render(svg) else { throw ClipRenderer.Problem.pictures }
            images.append(image)
        }
        return images
    }

    // MARK: - A picture story as a video

    /// Picture stories whose video is being made, and how far it is.
    @Published private(set) var filming: [String: Double] = [:]

    /// A picture story as a video with music, made only when the owner asks for it. It is kept beside the clips.
    func film(slideshow b: Block) async throws -> URL {
        let pictures = b.pictures, mood = b.mood ?? .calm, title = b.title
        guard filming[b.id] == nil, !pictures.isEmpty else { throw CancellationError() }
        let key = Self.hash((["slides-2", String(Self.version), title, mood.rawValue] + pictures).joined(separator: "\u{1F}"))
        let folder = Self.folder(journal: b.journalIDs.first ?? b.id), done = folder.appendingPathComponent(key, isDirectory: true)
        let name = Self.fileName(title.isEmpty ? "Picture story" : title), video = done.appendingPathComponent(name + ".mp4")
        if FileManager.default.fileExists(atPath: video.path) { return video }
        filming[b.id] = 0
        let work = folder.appendingPathComponent(key + "-making", isDirectory: true), id = b.id
        defer { filming[id] = nil; try? FileManager.default.removeItem(at: work) }
        let images = try await Self.images(pictures)
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try await Task.detached(priority: .userInitiated) {
            let sound = work.appendingPathComponent("sound.m4a")
            let score = try ClipRenderer.silent(title: title, texts: pictures.map(SVGCheck.words), images: images, mood: mood, sound: sound)
            _ = try await ClipRenderer.film(score, sound: sound, folder: work, name: name) { part in
                Task { @MainActor in if VoiceClipStore.shared.filming[id] != nil { VoiceClipStore.shared.filming[id] = part } }
            }
            try? FileManager.default.removeItem(at: sound)
        }.value
        try? FileManager.default.removeItem(at: done)
        try FileManager.default.moveItem(at: work, to: done)
        return video
    }

    /// Every recording of an entry that is still on this phone, the first one first.
    private static func recordings(of j: Journal?) -> [URL] {
        guard let j, !j.deleted else { return [] }
        return j.audioPaths
            .compactMap { AudioRecorder.absoluteURL(forMediaRelativePath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Uses the recording that holds the words. Recordings without word timings are transcribed
    /// again first, on this phone.
    nonisolated private static func score(_ clip: ClipSpec, title: String, recordings: [URL], sound: URL, slides: ClipSlides?) async throws -> ClipScore {
        var problem: Error = ClipPlan.Problem.notFound
        for url in recordings {
            if TimedTranscriptStore.load(for: url) == nil { _ = await Transcriber.transcribe(url: url, requireTiming: true) }
            guard let transcript = TimedTranscriptStore.load(for: url) else { continue }
            do {
                return try ClipRenderer.compose(clip, title: title, recording: url, transcript: transcript, sound: sound, slides: slides)
            } catch let error as ClipPlan.Problem { problem = error }
        }
        throw problem
    }
}

/// A voice clip in the Feed: its first words with a play button. It plays as soon as its sound is cut:
/// until the video is made, the same pictures are drawn while it plays.
struct VoiceClipView: View {
    @ObservedObject private var clips = VoiceClipStore.shared
    @Environment(\.scenePhase) private var scenePhase
    let block: Block
    @State private var player: AVPlayer?
    /// Set while the clip plays without its video. It stays when the video arrives, so that nothing jumps.
    @State private var live: VoiceClipStore.Preview?

    var body: some View {
        Group {
            if let live, let player {
                ClipStage(score: live.score, player: player) { stop() }
                    .aspectRatio(9 / 16, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 560)
                    .background(.black)
            } else if case .ready(let files) = clips.state(of: block) {
                if let player {
                    VideoPlayer(player: player)
                        .aspectRatio(9 / 16, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 560)
                        .background(.black)
                } else {
                    playButton(Still(url: files.still, preview: clips.preview(of: block)?.still)) { play(files.video) }
                }
            } else if let preview = clips.preview(of: block) {
                playButton(Still(preview: preview.still)) {
                    live = preview
                    play(preview.sound)
                }
            } else {
                switch clips.state(of: block) {
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        Button("Try again") { clips.prepare(block, again: true) }.font(.footnote)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .waiting, .making:
                    HStack {
                        Label(block.clip?.spoken == nil ? "Finding the words in your recording…" : "Putting voice and pictures together…", systemImage: "waveform")
                        Spacer()
                        ProgressView()
                    }
                    .font(.footnote)
                    .padding(12)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                case nil, .ready:
                    Label("Your clip is made on this iPhone while SlowClaw is open.", systemImage: "waveform").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onAppear { clips.prepare(block) }
        .onChange(of: block) { stop(); clips.prepare(block) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { clips.prepare(block) } }
        .onDisappear { player?.pause() }
    }

    private func stop() {
        player?.pause()
        player = nil
        live = nil
    }

    private func playButton(_ still: Still, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            still.overlay {
                Image(systemName: "play.fill").font(.title).foregroundStyle(.white)
                    .padding(18).background(.black.opacity(0.55), in: Circle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play clip")
    }

    private func play(_ url: URL) {
        // Heard even when the ring switch is on silent, like any video the owner chose to play.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let p = AVPlayer(url: url)
        player = p
        p.play()
    }

    private struct Still: View {
        var url: URL?
        var preview: UIImage?
        @State private var file: UIImage?
        var body: some View {
            Color.black
                .aspectRatio(9 / 16, contentMode: .fit)
                .overlay { if let image = file ?? preview { Image(uiImage: image).resizable().scaledToFit() } }
                .frame(maxWidth: .infinity, maxHeight: 560)
                .task(id: url) { if let url { file = UIImage(contentsOfFile: url.path) } }
        }
    }
}
