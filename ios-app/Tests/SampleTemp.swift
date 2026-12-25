import XCTest
@testable import SlowClaw

final class SampleTemp: XCTestCase {
    func testSample() async throws {
        let b = Bundle(for: Self.self)
        let t = try JSONDecoder().decode(TimedTranscript.self, from: Data(contentsOf: XCTUnwrap(b.url(forResource: "sample", withExtension: "json"))))
        let folder = URL(fileURLWithPath: "/tmp/clip-sample")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let start = Date()
        let q = ["When I keep a thought in my head, it goes round and round. The moment I say it out loud, it becomes something I can look at.", "Maybe that is all a journal is. Not a record of the day, but a way of hearing yourself think."]
        _ = try await ClipRenderer.render(ClipSpec(journalID: "j", quotes: q, mood: .warm), title: "Why I say it out loud",
            recording: XCTUnwrap(b.url(forResource: "sample", withExtension: "m4a")), transcript: t, folder: folder, name: "sample")
        print("SAMPLE took", Date().timeIntervalSince(start))
    }
}
