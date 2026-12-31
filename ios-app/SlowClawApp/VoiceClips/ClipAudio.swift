import AVFoundation

/// The sound of a voice clip: the cuts joined, levelled, over quiet music. Plain arithmetic on
/// samples, all on this phone.
enum ClipAudio {
    static let rate = 48_000.0
    /// Music alone before the first word and after the last one.
    static let intro = 0.7, outro = 1.8
    /// Seconds at the end of each music file that repeat its beginning (tools/clip-music/make.py).
    static let loopTail = 2.0

    struct Mix {
        var left: [Float], right: [Float]
        /// The voice alone, for the drawn sound wave.
        var voice: [Float]
    }

    enum Problem: LocalizedError {
        case unreadable
        var errorDescription: String? { "The recording could not be read." }
    }

    // MARK: - Reading

    /// Part of an audio file as one channel at `rate`.
    static func read(_ url: URL, from start: Double = 0, to end: Double? = nil) throws -> [Float] {
        try channels(url, from: start, to: end, count: 1)[0]
    }

    static func channels(_ url: URL, from start: Double = 0, to end: Double? = nil, count: Int) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let first = min(file.length, max(0, AVAudioFramePosition(start * format.sampleRate)))
        let last = min(file.length, end.map { AVAudioFramePosition($0 * format.sampleRate) } ?? file.length)
        guard last > first, let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(count), interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else { throw Problem.unreadable }
        file.framePosition = first
        let capacity = AVAudioFrameCount(Double(last - first) * rate / format.sampleRate) + 4096
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { throw Problem.unreadable }
        var failure: NSError?, unread: Error?
        // Piece by piece until the end: one read of a compressed file may bring less than it was asked for.
        let status = converter.convert(to: out, error: &failure) { _, state in
            let left = last - file.framePosition
            if left > 0 {
                do { try file.read(into: source, frameCount: AVAudioFrameCount(min(left, 65_536))) } catch { unread = error; source.frameLength = 0 }
                if source.frameLength > 0 { state.pointee = .haveData; return source }
            }
            state.pointee = .endOfStream
            return nil
        }
        if let unread { throw unread }
        guard status != .error, failure == nil, out.frameLength > 0, let data = out.floatChannelData else { throw failure ?? Problem.unreadable }
        return (0..<count).map { Array(UnsafeBufferPointer(start: data[$0], count: Int(out.frameLength))) }
    }

    // MARK: - Listening

    /// Loudness (root mean square) of each 20 ms.
    static func levels(_ x: [Float], step: Int = Int(rate / 50)) -> [Float] {
        stride(from: 0, to: x.count, by: step).map { i in
            let part = x[i..<min(i + step, x.count)]
            return (part.reduce(Float(0)) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
        }
    }

    /// How loud the speech is: the level that only the loudest tenth exceeds.
    static func speechLevel(_ levels: [Float]) -> Float {
        let sorted = levels.sorted()
        return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
    }

    /// Listens to a part of the recording that starts at `offset` seconds: where is it quiet?
    static func loudness(_ x: [Float], offset: Double) -> ClipPlan.Loudness {
        let step = ClipPlan.Loudness.step, levels = levels(x, step: Int(rate * step))
        // Quiet is far below the voice. Outdoors nothing is, so there it is what comes close to the
        // background: the level that only the quietest tenth stays under.
        let speech = speechLevel(levels), background = levels.isEmpty ? 0 : levels.sorted()[levels.count / 10]
        let limit = max(speech * 0.06, min(background * 1.8, speech * 0.2))
        var quiet: [ClipPlan.Cut] = [], start: Int?
        for i in 0...levels.count {
            if i < levels.count, levels[i] < limit { if start == nil { start = i } }
            else if let s = start {
                let found = ClipPlan.Cut(start: offset + Double(s) * step, end: offset + Double(i) * step)
                // A crackle shorter than 30 ms does not end a silence.
                if let last = quiet.last, found.start - last.end <= 0.03 { quiet[quiet.count - 1].end = found.end } else { quiet.append(found) }
                start = nil
            }
        }
        return .init(start: offset, levels: levels, quiet: quiet)
    }

    // MARK: - Mixing

    /// Joins the cuts, each eased in and out over 10 ms so that no join clicks.
    static func join(_ parts: [[Float]]) -> [Float] {
        let ease = Int(rate * 0.01)
        return parts.flatMap { part -> [Float] in
            var p = part
            let n = min(ease, p.count / 2)
            for i in 0..<n { let g = Float(i) / Float(n); p[i] *= g; p[p.count - 1 - i] *= g }
            return p
        }
    }

    /// A spoken line without the silence around it.
    static func trim(_ x: [Float]) -> [Float] {
        let step = Int(rate / 50), all = levels(x, step: step), limit = speechLevel(all) * 0.05
        guard limit > 0, let first = all.firstIndex(where: { $0 > limit }), let last = all.lastIndex(where: { $0 > limit }) else { return x }
        return Array(x[max(0, (first - 2) * step)..<min(x.count, (last + 7) * step)])
    }

    /// The pause between two lines of a computer voice.
    static let breath = 0.45

    /// Lines one after the other, and where each begins and ends in seconds.
    static func line(up lines: [[Float]]) -> (voice: [Float], times: [ClipPlan.Cut]) {
        var voice: [Float] = [], times: [ClipPlan.Cut] = []
        for (k, x) in lines.enumerated() {
            if k > 0 { voice += [Float](repeating: 0, count: Int(breath * rate)) }
            let start = Double(voice.count) / rate
            voice += join([trim(x)])
            times.append(.init(start: start, end: Double(voice.count) / rate))
        }
        return (voice, times)
    }

    /// Music alone, for pictures that nobody speaks over.
    static func tune(_ music: [[Float]]?, length: Double) -> Mix {
        let n = Int(length * rate), silence = [Float](repeating: 0, count: n)
        guard let music, music.count == 2 else { return Mix(left: silence, right: silence, voice: silence) }
        let loud = speechLevel(levels(music[0])), gain: Float = loud > 0 ? 0.1 / loud : 0
        let fadeIn = Float(rate * 0.5), fadeOut = Float(rate * 1.6)
        let sides = music.map { side -> [Float] in
            var out = loop(side, length: n)
            for i in 0..<n {
                let ends: Float = min(1, Float(i) / fadeIn, Float(n - i) / fadeOut)
                out[i] = soft(out[i] * gain * ends)
            }
            return out
        }
        return Mix(left: sides[0], right: sides[1], voice: silence)
    }

    /// Repeats a music file for as long as needed, blending the end of each round into the next.
    static func loop(_ x: [Float], length: Int) -> [Float] {
        let tail = Int(loopTail * rate), round = x.count - tail
        guard round > tail else { return Array((x + [Float](repeating: 0, count: length)).prefix(length)) }
        return (0..<length).map { i in
            let k = i % round
            guard i >= round, k < tail else { return x[k] }
            let g = Float(k) / Float(tail)
            return x[k] * g + x[round + k] * (1 - g)
        }
    }

    /// Removes rumble (wind, handling) below the voice.
    static func highPass(_ x: [Float], below hz: Double = 75) -> [Float] {
        let k = Float(exp(-2 * Double.pi * hz / rate))
        var last: Float = 0, out: Float = 0
        return x.map { s in out = k * (out + s - last); last = s; return out }
    }

    static func mix(voice raw: [Float], music: [[Float]]?) -> Mix {
        let before = Int(intro * rate), after = Int(outro * rate)
        let clean = highPass(raw)
        // Bring quiet and loud recordings to the same level; very quiet ones only so far, or the
        // room would be as loud as the voice.
        let level = speechLevel(levels(clean))
        let gain = level > 0 ? min(16, 0.2 / level) : 1
        let voice = [Float](repeating: 0, count: before) + clean.map { soft($0 * gain) } + [Float](repeating: 0, count: after)
        guard let music, music.count == 2 else { return Mix(left: voice, right: voice, voice: voice) }

        let n = voice.count
        let sides = music.map { loop($0, length: n) }
        let loud = speechLevel(levels(sides[0]))
        // Under the voice the music sits about 17 dB lower; alone at both ends, about 9.
        let under: Float = loud > 0 ? 0.2 * 0.14 / loud : 0, alone: Float = under * 2.5
        let fadeIn = Int(rate * 0.4), swell = Int(rate * 0.5), fadeOut = Int(rate * 1.3), voiceEnd = n - after
        func strength(_ i: Int) -> Float {
            var g = alone
            if i >= before { g = max(under, alone - (alone - under) * Float(i - before) / Float(swell)) }
            if i >= voiceEnd { g = min(alone, under + (alone - under) * Float(i - voiceEnd) / Float(swell)) }
            return g * min(1, Float(i) / Float(fadeIn)) * min(1, Float(n - i) / Float(fadeOut))
        }
        var left = voice, right = voice
        for i in 0..<n {
            let g = strength(i)
            left[i] = soft(left[i] + sides[0][i] * g)
            right[i] = soft(right[i] + sides[1][i] * g)
        }
        return Mix(left: left, right: right, voice: voice)
    }

    /// Leaves normal levels alone and rounds off peaks, so nothing clips.
    static func soft(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.6 else { return x }
        return (0.6 + 0.35 * tanh((a - 0.6) / 0.35)) * (x < 0 ? -1 : 1)
    }

    /// Writes the mix as an AAC file.
    static func write(_ mix: Mix, to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let step = 48_000
        for start in stride(from: 0, to: mix.left.count, by: step) {
            let n = min(step, mix.left.count - start)
            guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n)),
                  let data = b.floatChannelData else { throw Problem.unreadable }
            b.frameLength = AVAudioFrameCount(n)
            for i in 0..<n { data[0][i] = mix.left[start + i]; data[1][i] = mix.right[start + i] }
            try file.write(from: b)
        }
    }

    static func music(_ mood: ClipMood) -> [[Float]]? {
        guard mood != .none, let url = Bundle.main.url(forResource: "clip-" + mood.rawValue, withExtension: "m4a") else { return nil }
        return try? channels(url, count: 2)
    }
}
