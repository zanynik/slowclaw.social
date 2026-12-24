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
        await recorder.startRecording()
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

/// The text of a comment, typed or spoken.
struct SpokenNoteField: View {
    /// Longer comments are cut when saved (the database holds this many characters).
    static let limit = 4000

    let prompt: String
    @Binding var text: String
    @ObservedObject var spoken: SpokenNote
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text, axis: .vertical)
            .lineLimit(4...12)
            .focused($focused)
            .disabled(spoken.phase != .idle)
            .onAppear { if text.isEmpty, spoken.phase == .idle { focused = true } }
        if spoken.phase == .recording, !spoken.recorder.transcript.isEmpty {
            Text(spoken.recorder.transcript).foregroundStyle(.secondary)
        }
        Button {
            if spoken.phase == .recording { spoken.stop(into: $text) } else { focused = false; Task { await spoken.start() } }
        } label: {
            switch spoken.phase {
            case .idle:
                Label(text.isEmpty ? "Speak your comment" : "Speak more", systemImage: "mic.fill")
            case .starting:
                Label("Starting…", systemImage: "mic")
            case .recording:
                HStack {
                    Label("Stop", systemImage: "stop.circle.fill")
                    Spacer()
                    Text(spoken.recorder.elapsedLabel).monospacedDigit()
                }
                .foregroundStyle(.red)
            case .writing:
                HStack(spacing: 8) { ProgressView(); Text("Writing it out…") }
            }
        }
        .disabled(spoken.phase == .starting || spoken.phase == .writing)
        if let problem = spoken.problem {
            Text(problem).font(.footnote).foregroundStyle(.orange)
        }
        if text.count > Self.limit {
            Text("Only the first \(Self.limit) characters are kept.").font(.footnote).foregroundStyle(.orange)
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
