import Foundation

/// Native speech spans: normally words, occasionally a short utterance. Never
/// invent timing inside a span or align rewritten text by a character ratio.
struct TimedTranscript: Codable, Sendable {
    struct Word: Codable, Sendable, Equatable {
        let text: String
        let start: Double
        let end: Double
    }
    var version = 1
    let text: String
    let words: [Word]

    var valid: Bool {
        guard version == 1, !text.isEmpty, !words.isEmpty, words.count <= 100_000 else { return false }
        var previous = -1.0
        for word in words {
            guard !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  word.start.isFinite, word.end.isFinite, word.start >= 0,
                  word.end > word.start, word.start >= previous else { return false }
            previous = word.start
        }
        return true
    }
}

enum TimedTranscriptStore {
    struct AudioStamp: Codable, Equatable, Sendable {
        let size: Int
        let modified: Date
    }
    private struct Record: Codable {
        let audio: AudioStamp
        let transcript: TimedTranscript
    }
    static func stamp(_ url: URL) -> AudioStamp? {
        // URL.resourceValues can reuse cached values after the file changes.
        // Read filesystem attributes afresh for every source-identity check.
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = values[.size] as? NSNumber, let date = values[.modificationDate] as? Date else { return nil }
        return .init(size: size.intValue, modified: date)
    }
    static func url(for audio: URL) -> URL { audio.appendingPathExtension("words.json") }
    static func load(for audio: URL) -> TimedTranscript? {
        guard let data = try? Data(contentsOf: url(for: audio)), data.count <= 24_000_000,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.audio == stamp(audio), record.transcript.valid else { return nil }
        return record.transcript
    }
    static func save(_ transcript: TimedTranscript, for audio: URL, expected: AudioStamp? = nil) throws {
        guard transcript.valid, let current = stamp(audio), expected == nil || expected == current else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try JSONEncoder().encode(Record(audio: current, transcript: transcript))
            .write(to: url(for: audio), options: [.atomic, .completeFileProtection])
    }
    static func remove(for audio: URL) { try? FileManager.default.removeItem(at: url(for: audio)) }
}
