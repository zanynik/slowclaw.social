import AVKit
import SwiftUI

/// Short films of storyboarded scenes, made by the works agent and kept in the owner's private
/// bucket. A clip is downloaded once, when it is first played, and then plays and shares offline.
@MainActor
final class ClipStore: ObservableObject {
    static let shared = ClipStore()

    @Published private(set) var files: [String: URL] = [:]
    @Published private(set) var loading: Set<String> = []
    @Published private(set) var failed: [String: String] = [:]

    /// `<user id>/<file>.mp4`, the same rule as the database check on `blocks.video`.
    nonisolated static func isSafe(_ path: String) -> Bool {
        path.range(of: #"^[0-9a-f-]{36}/[A-Za-z0-9_-]{1,120}\.mp4$"#, options: .regularExpression) != nil
    }

    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Clips", isDirectory: true)
    }

    /// Finds a clip that was downloaded earlier, without using the network.
    func lookUp(_ path: String) {
        guard files[path] == nil, let name = path.split(separator: "/").last else { return }
        let file = Self.folder.appendingPathComponent(String(name))
        if FileManager.default.fileExists(atPath: file.path) { files[path] = file }
    }

    func load(_ path: String) async {
        lookUp(path)
        guard Self.isSafe(path), files[path] == nil, !loading.contains(path), let name = path.split(separator: "/").last else { return }
        loading.insert(path)
        failed[path] = nil
        defer { loading.remove(path) }
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            let file = Self.folder.appendingPathComponent(String(name))
            try await CloudSync.shared.downloadClip(path, to: file)
            files[path] = file
        } catch {
            failed[path] = error.localizedDescription
        }
    }
}

/// The block's picture with a play button; tapping it plays the film in place.
struct ClipView<Poster: View>: View {
    @ObservedObject private var clips = ClipStore.shared
    let path: String
    @ViewBuilder let poster: () -> Poster
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let player {
                VideoPlayer(player: player)
                    .aspectRatio(9 / 16, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 560)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Button { Task { await play() } } label: {
                    poster()
                        .overlay {
                            if clips.loading.contains(path) {
                                ProgressView().controlSize(.large).padding(14).background(.ultraThinMaterial, in: Circle())
                            } else {
                                Image(systemName: "play.fill").font(.title).foregroundStyle(.white)
                                    .padding(18).background(.black.opacity(0.55), in: Circle())
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play video")
            }
            if let message = clips.failed[path] {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { clips.lookUp(path) }
        .onDisappear { player?.pause() }
        .onChange(of: path) { player?.pause(); player = nil }
    }

    private func play() async {
        await clips.load(path)
        guard let file = clips.files[path] else { return }
        // Heard even when the ring switch is on silent, like any video the owner chose to play.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let p = AVPlayer(url: file)
        player = p
        p.play()
    }
}
