import AVKit
import CryptoKit
import SwiftUI

/// Makes the clips the agent picked, one at a time, and keeps them in the caches folder: iOS may
/// clear it, and the clip is then made again from the recording.
@MainActor
final class VoiceClipStore: ObservableObject {
    static let shared = VoiceClipStore()

    enum State: Equatable {
        case waiting, making(Double), ready(ClipRenderer.Files), failed(String)
    }

    /// By `key(for:)`, so that a changed passage, mood or title is a new clip.
    @Published private(set) var states: [String: State] = [:]
    private var queue: [Block] = []
    private var worker: Task<Void, Never>?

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
        // Clips without pictures keep the key they had.
        return hash(([String(version), b.id, b.title, clip.journalID, clip.mood.rawValue] + clip.quotes + b.pictures + (b.pictures.isEmpty ? [] : clip.cues ?? [])).joined(separator: "\u{1F}"))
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
        guard let key = Self.key(for: b), let files = files(for: b), !publishing.contains(b.id) else { return }
        publishing.insert(b.id)
        Task {
            defer { publishing.remove(b.id) }
            do {
                try await WorksStore.shared.publishClip(b, file: files.video)
                uploaded.insert(key)
            } catch { publishProblem = (b.id, error.localizedDescription) }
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
        if FileManager.default.fileExists(atPath: files.video.path) { states[key] = .ready(files); return }
        states[key] = .waiting
        queue.append(b)
        guard worker == nil else { return }
        worker = Task {
            while !queue.isEmpty { await make(queue.removeFirst()) }
            worker = nil
        }
    }

    /// The clips of a deleted entry hold its audio, so they go too.
    func journalDeleted(_ id: String) {
        queue.removeAll { $0.clip?.journalID == id }
        try? FileManager.default.removeItem(at: Self.folder(journal: id))
        for b in WorksStore.shared.blocks where b.clip?.journalID == id { if let key = Self.key(for: b) { states[key] = nil } }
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

    private func make(_ b: Block) async {
        guard let key = Self.key(for: b), let clip = b.clip else { return }
        // iOS stops video encoding in the background; the card asks again when it is next seen.
        guard UIApplication.shared.applicationState != .background else { states[key] = nil; return }
        let recordings = Self.recordings(of: Store.shared.journal(clip.journalID))
        guard !recordings.isEmpty else { states[key] = .failed("The recording for this clip is not on this iPhone."); return }
        states[key] = .making(0)
        let files = Self.files(b, clip: clip, key: key)
        let title = b.title
        // Render beside the final place and move it over when done, so a stopped one is never played.
        let done = files.video.deletingLastPathComponent()
        let work = done.deletingLastPathComponent().appendingPathComponent(key + "-making", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            var slides: ClipSlides?
            if !b.pictures.isEmpty {
                var images: [UIImage] = []
                for svg in b.pictures {
                    guard let image = await SVGRaster.render(svg) else { throw ClipRenderer.Problem.pictures }
                    images.append(image)
                }
                slides = ClipSlides(images: images, cues: clip.cues ?? [])
            }
            let drawn = slides
            try? FileManager.default.removeItem(at: work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try await Task.detached(priority: .utility) {
                try await Self.render(clip, title: title, recordings: recordings, folder: work,
                                      name: files.video.deletingPathExtension().lastPathComponent, slides: drawn) { done in
                    Task { @MainActor in
                        if case .making = VoiceClipStore.shared.states[key] { VoiceClipStore.shared.states[key] = .making(done) }
                    }
                }
            }.value
            // The entry may have been deleted meanwhile.
            guard let j = Store.shared.journal(clip.journalID), !j.deleted else { states[key] = nil; return }
            try? FileManager.default.removeItem(at: done)
            try FileManager.default.moveItem(at: work, to: done)
            states[key] = .ready(files)
        } catch {
            states[key] = UIApplication.shared.applicationState == .active ? .failed(error.localizedDescription) : nil
        }
    }

    /// Every recording of an entry that is still on this phone, the first one first.
    private static func recordings(of j: Journal?) -> [URL] {
        guard let j, !j.deleted else { return [] }
        return ([j.audioPath].compactMap { $0 } + (j.moreAudio ?? []))
            .compactMap { AudioRecorder.absoluteURL(forMediaRelativePath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Uses the recording that holds the words. Recordings without word timings are transcribed
    /// again first, on this phone.
    nonisolated private static func render(_ clip: ClipSpec, title: String, recordings: [URL], folder: URL, name: String, slides: ClipSlides?,
                                           progress: @escaping @Sendable (Double) -> Void) async throws {
        var problem: Error = ClipPlan.Problem.notFound
        for url in recordings {
            if TimedTranscriptStore.load(for: url) == nil { _ = await Transcriber.transcribe(url: url, requireTiming: true) }
            guard let transcript = TimedTranscriptStore.load(for: url) else { continue }
            do {
                _ = try await ClipRenderer.render(clip, title: title, recording: url, transcript: transcript, folder: folder, name: name, slides: slides, progress: progress)
                return
            } catch let error as ClipPlan.Problem { problem = error }
        }
        throw problem
    }
}

/// A voice clip in the Feed: its first words with a play button, or how far the making is.
struct VoiceClipView: View {
    @ObservedObject private var clips = VoiceClipStore.shared
    @Environment(\.scenePhase) private var scenePhase
    let block: Block
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            switch clips.state(of: block) {
            case .ready(let files):
                if let player {
                    VideoPlayer(player: player)
                        .aspectRatio(9 / 16, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 560)
                        .background(.black)
                } else {
                    Button { play(files.video) } label: {
                        Still(url: files.still)
                            .overlay {
                                Image(systemName: "play.fill").font(.title).foregroundStyle(.white)
                                    .padding(18).background(.black.opacity(0.55), in: Circle())
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play clip")
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                    Button("Try again") { clips.prepare(block, again: true) }.font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .making(let done):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        // Before the first picture is drawn, the words are looked up in the recording.
                        Label(done == 0 ? "Finding the words in your recording…" : "Making your clip…", systemImage: "waveform")
                        Spacer()
                        if done > 0 { Text(done, format: .percent.precision(.fractionLength(0))).monospacedDigit() } else { ProgressView() }
                    }
                    if done > 0 { ProgressView(value: min(1, done)) }
                    Text("Keep SlowClaw open until it is done.").foregroundStyle(.secondary)
                }
                .font(.footnote)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            case .waiting:
                Label("Next in line: your clip is made after the one before it.", systemImage: "clock").font(.footnote).foregroundStyle(.secondary)
            case nil:
                Label("Your clip is made on this iPhone while SlowClaw is open.", systemImage: "waveform").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onAppear { clips.prepare(block) }
        .onChange(of: block) { player?.pause(); player = nil; clips.prepare(block) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { clips.prepare(block) } }
        .onDisappear { player?.pause() }
    }

    private func play(_ url: URL) {
        // Heard even when the ring switch is on silent, like any video the owner chose to play.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let p = AVPlayer(url: url)
        player = p
        p.play()
    }

    private struct Still: View {
        let url: URL
        @State private var image: UIImage?
        var body: some View {
            Color.black
                .aspectRatio(9 / 16, contentMode: .fit)
                .overlay { if let image { Image(uiImage: image).resizable().scaledToFit() } }
                .frame(maxWidth: .infinity, maxHeight: 560)
                .task(id: url) { image = UIImage(contentsOfFile: url.path) }
        }
    }
}
