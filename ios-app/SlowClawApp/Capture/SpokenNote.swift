import Combine
import SwiftUI

/// Speaks a comment instead of typing it: record, stop, and the words land in the text field to
/// check before saving. Uses the journal's recorder, but the audio is deleted once it is written
/// out, and nothing becomes a journal entry.
@MainActor
final class SpokenNote: ObservableObject {
    enum Phase { case idle, starting, recording, writing }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var problem: String?

    let recorder = AudioRecorder()
    private var closed = false
    private var forward: AnyCancellable?

    init() {
        forward = recorder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func start() async {
        guard phase == .idle else { return }
        problem = nil
        closed = false
        phase = .starting
        await recorder.startRecording(needsSpeech: true)
        if closed {
            // The sheet went away while the microphone was starting.
            await discard()
        } else if recorder.isRecording {
            phase = .recording
        } else {
            problem = recorder.errorMessage ?? "Could not start recording."
            phase = .idle
        }
    }

    /// Stops and returns the words. Nil when nothing was said or the sheet was closed.
    func finish() async -> String? {
        guard phase == .recording else { return nil }
        phase = .writing
        await recorder.finishRecording()
        var raw = recorder.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty, !closed, let url = recorder.recordedFileURL {
            raw = await Task.detached(priority: .userInitiated) { await Transcriber.transcribe(url: url) }.value
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        deleteAudio()
        phase = .idle
        guard !closed else { return nil }
        guard !raw.isEmpty else {
            problem = "No speech was recognized. Try again."
            return nil
        }
        // Rules only: a comment is an instruction, and a language model might follow it, not clean it.
        return BasicCleanup.clean(raw)
    }

    func stop(into text: Binding<String>) {
        Task { if let words = await finish() { text.wrappedValue = Self.adding(words, to: text.wrappedValue) } }
    }

    /// The sheet is gone: stop the microphone and keep nothing.
    func close() {
        closed = true
        if phase == .recording { Task { await discard() } }
    }

    private func discard() async {
        phase = .writing
        if recorder.isRecording { await recorder.finishRecording() }
        deleteAudio()
        phase = .idle
    }

    private func deleteAudio() {
        if let url = recorder.recordedFileURL {
            try? FileManager.default.removeItem(at: url)
            TimedTranscriptStore.remove(for: url)
        }
        recorder.recordedFileURL = nil
        recorder.transcript = ""
    }

    /// Spoken words go after anything already written.
    nonisolated static func adding(_ spoken: String, to text: String) -> String {
        let before = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return before.isEmpty ? spoken : before + "\n\n" + spoken
    }
}

/// Comments, for the Feed and Discover: a low panel over the lower part of the screen, so that the card stays in view above it.
/// One line to type in, the mic beside it, and nothing opens the keyboard before it is asked for.
struct CommentPanel: View {
    /// Longer comments are cut when saved (the database holds this many characters).
    static let limit = 4000

    let prompt: String
    /// Who reads it, and when.
    let hint: String
    let earlier: [String]
    let send: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var showsEarlier = false
    @State private var height: CGFloat = 130
    @StateObject private var spoken = SpokenNote()

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !earlier.isEmpty {
                Button(showsEarlier ? "Hide earlier comments" : "Earlier comments (\(earlier.count))") { showsEarlier.toggle() }
                    .font(.footnote)
                if showsEarlier {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) { ForEach(earlier.indices, id: \.self) { Text(earlier[$0]) } }
                            .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 140)
                }
            }
            if spoken.phase == .recording, !spoken.recorder.transcript.isEmpty {
                Text(spoken.recorder.transcript).foregroundStyle(.secondary).lineLimit(4).truncationMode(.head)
            }
            HStack(alignment: .bottom, spacing: 12) {
                TextField(prompt, text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .disabled(spoken.phase != .idle)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 20))
                mic
                if spoken.phase == .idle, !isEmpty {
                    Button { send(text); dismiss() } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                        .accessibilityLabel("Send the comment")
                }
            }
            below.font(.footnote)
        }
        .padding(.horizontal).padding(.top, 24).padding(.bottom, 10)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .spokenNote(spoken, text: $text)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private var mic: some View {
        switch spoken.phase {
        case .idle:
            Button { Task { await spoken.start() } } label: { Image(systemName: "mic.fill").font(.title2).padding(.vertical, 5) }
                .accessibilityLabel(isEmpty ? "Speak your comment" : "Speak more")
        case .recording:
            Button { spoken.stop(into: $text) } label: { Image(systemName: "stop.circle.fill").font(.title).foregroundStyle(.red) }
                .accessibilityLabel("Stop")
        case .starting, .writing:
            ProgressView().padding(.vertical, 9)
        }
    }

    @ViewBuilder private var below: some View {
        if spoken.phase == .recording {
            Text("Listening… \(spoken.recorder.elapsedLabel)").monospacedDigit().foregroundStyle(.red)
        } else if spoken.phase == .writing {
            Text("Writing it out…").foregroundStyle(.secondary)
        } else if let problem = spoken.problem {
            HStack(alignment: .firstTextBaseline) {
                Text(problem).foregroundStyle(.orange)
                if spoken.recorder.needsSettings { Spacer(); OpenSettingsButton() }
            }
        } else if text.count > Self.limit {
            Text("Only the first \(Self.limit) characters are kept.").foregroundStyle(.orange)
        } else {
            Text(hint).foregroundStyle(.secondary)
        }
    }
}

/// Cards that scroll. The one that is commented on moves to the top, where the panel does not cover it.
struct CardScroll<Item: Identifiable, Content: View, Panel: View>: View {
    @Binding var commenting: Item?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let panel: (Item) -> Panel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The buttons behind the panel wait, because two panels cannot be open at once. Scrolling still works.
                content().allowsHitTesting(commenting == nil)
                // Room for the last card to move up.
                if commenting != nil { Color.clear.frame(height: 500) }
            }
            .onChange(of: commenting?.id) { _, id in
                guard let id else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(50))
                    withAnimation { proxy.scrollTo(id, anchor: .top) }
                }
            }
            .sheet(item: $commenting) { panel($0).presentationBackgroundInteraction(.enabled) }
        }
    }
}

extension View {
    /// Goes on the whole sheet, not on the field: a form row also "disappears" when it scrolls away.
    func spokenNote(_ spoken: SpokenNote, text: Binding<String>) -> some View {
        interactiveDismissDisabled(spoken.phase != .idle)
            .onDisappear { spoken.close() }
            // A call or unplugged headphones pause the recorder: write out what was said so far.
            .onChange(of: spoken.recorder.isPaused) { _, paused in if paused { spoken.stop(into: text) } }
            .onChange(of: spoken.recorder.isRecording) { _, recording in if !recording { spoken.stop(into: text) } }
    }
}
