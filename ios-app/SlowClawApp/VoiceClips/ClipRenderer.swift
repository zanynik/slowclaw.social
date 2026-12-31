import AVFoundation
import UIKit

/// Draws one frame of a voice clip: a slow, soft background, the title, the words that are being
/// said, and the sound wave filling up. 1080 × 1920, for Reels, Shorts and Stories.
/// It keeps what it has drawn, so use one from a single thread at a time.
final class ClipPicture: @unchecked Sendable {
    static let size = CGSize(width: 1080, height: 1920)
    static let framesPerSecond = 30
    /// Sharp enough for the card in the Feed.
    static let screenScale: CGFloat = 0.75

    let title: String
    let pages: [[ClipPlan.Word]]
    let length: Double
    /// Pictures that are shown while the voice is heard, each from its moment on.
    private let slides: [(image: UIImage, start: Double)]
    private let bars: [CGFloat]
    private let frame: CGRect
    private let note: String?
    private let look: Look
    /// The background is drawn small and enlarged: it is all blur, and this keeps rendering quick.
    private let small: CGContext
    /// Enlarging it is still the slowest part. It moves so slowly that ten times a second is enough, so
    /// it is kept here in full size, with the title.
    private let backdrop: CGContext
    private var backdropImage: CGImage?
    private var backdropStep = -1
    private static let backdropsPerSecond = 10.0
    private let scale: CGFloat
    /// The size of the words on each page and the room they take, measured once.
    private var fits: [Int: (points: Int, frame: CGRect)] = [:]

    struct Look {
        var top: UIColor, bottom: UIColor, glows: [UIColor], accent: UIColor
        static func of(_ mood: ClipMood) -> Look {
            func c(_ hex: UInt32) -> UIColor {
                UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
            }
            switch mood {
            case .calm, .none: return Look(top: c(0x14263B), bottom: c(0x0C1624), glows: [c(0x2F6C86), c(0x24507A), c(0x3B8577)], accent: c(0x9FE0D2))
            case .warm: return Look(top: c(0x3A1F2B), bottom: c(0x1E1119), glows: [c(0xA4513A), c(0x7A3350), c(0xB9793A)], accent: c(0xFFD08A))
            case .bright: return Look(top: c(0x123B3A), bottom: c(0x0B2226), glows: [c(0x2E8C6A), c(0x9A8B35), c(0x1F7489)], accent: c(0xFFE27A))
            case .wonder: return Look(top: c(0x241D45), bottom: c(0x120F26), glows: [c(0x5B4BB0), c(0x8A4A93), c(0x2F5FA8)], accent: c(0xD9C6FF))
            case .tense: return Look(top: c(0x2A2024), bottom: c(0x121014), glows: [c(0x7C3434), c(0x4A3A4E), c(0x6B4A2C)], accent: c(0xFFB199))
            }
        }
    }

    /// `words` and `voice` are timed from the start of the clip, music included.
    convenience init?(title: String, words: [ClipPlan.Word], voice: [Float], length: Double, mood: ClipMood, slides: ClipSlides? = nil) {
        self.init(ClipScore(title: title, words: words, bars: ClipScore.bars(voice), length: length, mood: mood, slides: slides))
    }

    /// `scale` makes a smaller picture, for the screen: it expects a context of `size` times `scale`.
    init?(_ score: ClipScore, scale: CGFloat = 1) {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let small = CGContext(data: nil, width: 270, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let backdrop = Self.canvas(scale: scale) else { return nil }
        self.small = small
        self.backdrop = backdrop
        self.scale = scale
        title = score.title
        pages = ClipPlan.pages(score.words)
        length = score.length
        bars = score.bars
        look = .of(score.mood)
        note = score.note
        let turns = score.slides.map { $0.starts ?? ClipPlan.turns(score.words, cues: $0.cues, count: $0.images.count) } ?? []
        let frame = score.words.isEmpty ? Self.alone : Self.frame
        self.frame = frame
        // Brought to their size once, and a little larger because they move closer.
        slides = zip(score.slides?.images ?? [], turns).map { (Self.fitted($0, to: frame.size, ground: Look.of(score.mood).bottom, scale: scale), $1) }
    }

    /// A bitmap for a picture at `scale`, laid out like the frames of the video.
    static func canvas(scale: CGFloat) -> CGContext? {
        CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// The moment whose picture stands for the clip: the first words are lit up.
    var stillTime: Double { min(max(0, length - 0.05), (pages.first?.last?.start ?? 1) + 0.1) }

    /// Everything a frame depends on. Two frames with the same moment are the same picture.
    struct Moment: Equatable { var backdrop: Int, page: Int?, word: Int?, bars: Int, picture: Double? }

    func moment(at time: Double) -> Moment {
        let page = page(at: time)
        return Moment(backdrop: Int(time * Self.backdropsPerSecond), page: page,
                      word: page.flatMap { pages[$0].lastIndex { $0.start <= time } },
                      bars: bars.indices.filter { played($0, time) }.count, picture: slides.isEmpty ? nil : time)
    }

    func draw(at time: Double, in context: CGContext) {
        let size = Self.size
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        renewBackdrop(time)
        if let image = backdropImage {
            context.saveGState()
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(origin: .zero, size: size))
            context.restoreGState()
        }
        context.interpolationQuality = .medium

        // UIKit text wants the origin at the top left.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext(); context.restoreGState() }
        if slides.isEmpty {
            words(time)
            wave(time)
        } else if pages.isEmpty {
            // The pictures of a story have their words in them.
            pictures(time)
        } else {
            pictures(time)
            words(time, middle: 1530, height: 230, largest: 64, smallest: 40)
            wave(time, middle: 1730, tallest: 70)
        }
    }

    /// Background and title.
    private func renewBackdrop(_ time: Double) {
        let step = Int(time * Self.backdropsPerSecond)
        guard step != backdropStep || backdropImage == nil else { return }
        backdropStep = step
        backdropImage = nil
        let size = Self.size
        background(Double(step) / Self.backdropsPerSecond)
        backdrop.saveGState()
        backdrop.scaleBy(x: scale, y: scale)
        backdrop.interpolationQuality = .medium
        if let image = small.makeImage() { backdrop.draw(image, in: CGRect(origin: .zero, size: size)) }
        backdrop.translateBy(x: 0, y: size.height)
        backdrop.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(backdrop)
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        if slides.isEmpty {
            NSAttributedString(string: title, attributes: [
                .font: UIFont.systemFont(ofSize: 44, weight: .semibold), .foregroundColor: look.accent, .paragraphStyle: centred,
            ]).draw(with: CGRect(x: 110, y: 270, width: size.width - 220, height: 170),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        } else if !pages.isEmpty {
            centred.lineBreakMode = .byTruncatingTail
            let font = Self.titleFont(title)
            NSAttributedString(string: title, attributes: [
                .font: font, .foregroundColor: look.accent, .paragraphStyle: centred,
            ]).draw(in: CGRect(x: Self.edge, y: 113 - font.lineHeight / 2, width: size.width - 2 * Self.edge, height: ceil(font.lineHeight) + 4))
            if let note {
                NSAttributedString(string: note, attributes: [
                    .font: UIFont.systemFont(ofSize: 28, weight: .medium), .foregroundColor: UIColor.white.withAlphaComponent(0.6), .paragraphStyle: centred,
                ]).draw(in: CGRect(x: 80, y: 1800, width: size.width - 160, height: 40))
            }
        }
        UIGraphicsPopContext()
        backdrop.restoreGState()
        backdropImage = backdrop.makeImage()
    }

    static let frame = CGRect(x: 60, y: 170, width: 960, height: 1200)
    /// Without a voice they stand in the middle, away from the edges, which a player that fills a narrow screen cuts off.
    static let alone = CGRect(x: 60, y: 360, width: 960, height: 1200)
    /// Words keep this far from both sides, for the same reason.
    static let edge: CGFloat = 110

    /// A long title gets smaller letters, so that its end is not cut off.
    static func titleFont(_ title: String) -> UIFont {
        for points in stride(from: 40, to: 24, by: -2) {
            let font = UIFont.systemFont(ofSize: CGFloat(points), weight: .semibold)
            if (title as NSString).size(withAttributes: [.font: font]).width <= size.width - 2 * edge { return font }
        }
        return .systemFont(ofSize: 24, weight: .semibold)
    }

    private static func fitted(_ image: UIImage, to frame: CGSize, ground: UIColor, scale pixels: CGFloat) -> UIImage {
        let size = CGSize(width: frame.width * 1.05, height: frame.height * 1.05)
        let format = UIGraphicsImageRendererFormat()
        format.scale = pixels
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            ground.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let scale = min(size.width / max(image.size.width, 1), size.height / max(image.size.height, 1))
            let w = image.size.width * scale, h = image.size.height * scale
            image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
    }

    /// Which picture is shown at a moment.
    func slide(at time: Double) -> Int? { slides.lastIndex { $0.start <= time } }

    /// The picture of the moment, moving slowly closer, and the one before it while it fades.
    private func pictures(_ time: Double) {
        guard let now = slide(at: time), let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        defer { context.restoreGState() }
        UIBezierPath(roundedRect: frame, cornerRadius: 36).addClip()
        func show(_ index: Int, alpha: Double) {
            let start = slides[index].start, end = index + 1 < slides.count ? slides[index + 1].start : length
            // A picture with words in it stays as it is: moving closer would push them over the edge.
            let closer = pages.isEmpty ? 0 : 0.05 * min(1, (time - start) / max(end - start, 1))
            let r = frame.insetBy(dx: -frame.width * closer / 2, dy: -frame.height * closer / 2)
            slides[index].image.draw(in: r, blendMode: .normal, alpha: alpha)
        }
        let shown = now == 0 ? 1 : min(1, (time - slides[now].start) / 0.35)
        if shown < 1 { show(now - 1, alpha: 1) }
        show(now, alpha: shown)
    }

    private func background(_ time: Double) {
        let w = 270.0, h = 480.0, space = CGColorSpaceCreateDeviceRGB()
        if let g = CGGradient(colorsSpace: space, colors: [look.bottom.cgColor, look.top.cgColor] as CFArray, locations: [0, 1]) {
            small.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h), options: [])
        }
        for (k, color) in look.glows.enumerated() {
            let a = Double(k) * 2.1
            let centre = CGPoint(x: w * (0.5 + 0.42 * sin(time * 0.17 + a)), y: h * (0.5 + 0.36 * cos(time * 0.13 + a * 1.7)))
            let colors = [color.withAlphaComponent(0.55).cgColor, color.withAlphaComponent(0.18).cgColor, color.withAlphaComponent(0).cgColor]
            guard let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.5, 1]) else { continue }
            small.drawRadialGradient(g, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: 210, options: [])
        }
    }

    /// The page being read at a moment: it comes up just before its first word.
    func page(at time: Double) -> Int? {
        pages.lastIndex { ($0.first?.start ?? 0) - 0.15 <= time }
    }

    private func words(_ time: Double, middle: Double = 930, height: Double = 860, largest: Int = 96, smallest: Int = 48) {
        guard let index = page(at: time) ?? (pages.isEmpty ? nil : 0) else { return }
        let page = pages[index]
        let current = page.lastIndex { $0.start <= time }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 14
        let text = NSMutableAttributedString()
        for (i, w) in page.enumerated() {
            let color: UIColor
            if let current, i <= current { color = i == current ? look.accent : .white } else { color = UIColor.white.withAlphaComponent(0.34) }
            text.append(NSAttributedString(string: (i == 0 ? "" : " ") + w.text, attributes: [.foregroundColor: color]))
        }
        let box = CGSize(width: Self.size.width - 2 * Self.edge, height: height)
        var frame = CGRect.zero
        func set(_ points: Int) -> UIFont {
            let font = UIFont.systemFont(ofSize: CGFloat(points), weight: .bold)
            text.addAttributes([.font: font, .paragraphStyle: style], range: NSRange(location: 0, length: text.length))
            return font
        }
        if let fit = fits[index] {
            _ = set(fit.points)
            frame = fit.frame
        } else {
            // The largest size that fits. Measured without a limit: with one, only the lines inside it are counted, and the rest is lost.
            let endless = CGSize(width: box.width, height: .greatestFiniteMagnitude)
            for points in stride(from: largest, through: smallest, by: -8) {
                let font = set(points)
                frame = text.boundingRect(with: endless, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                fits[index] = (points, frame)
                let longest = page.map { ($0.text as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
                if frame.height <= box.height, longest <= box.width { break }
            }
        }
        text.draw(with: CGRect(x: Self.edge, y: middle - frame.height / 2, width: box.width, height: ceil(frame.height) + 40),
                  options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    private func played(_ bar: Int, _ time: Double) -> Bool { Double(bar) / Double(bars.count) <= time / length }

    private func wave(_ time: Double, middle: Double = 1500, tallest: Double = 110) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let left = 140.0, width = Self.size.width - 280, step = width / Double(bars.count)
        for (i, level) in bars.enumerated() {
            let height = max(8, level * tallest)
            context.setFillColor(played(i, time) ? look.accent.cgColor : UIColor.white.withAlphaComponent(0.25).cgColor)
            let bar = CGRect(x: left + Double(i) * step + step * 0.2, y: middle - height / 2, width: step * 0.6, height: height)
            context.addPath(UIBezierPath(roundedRect: bar, cornerRadius: step * 0.3).cgPath)
            context.fillPath()
        }
    }
}

/// The pictures of a clip, drawn, and the words at which they change, or the seconds when those are known.
struct ClipSlides: @unchecked Sendable { var images: [UIImage]; var cues: [String]; var starts: [Double]? = nil }

/// A clip, cut and mixed: all it takes to play it at once, and to make its video.
struct ClipScore: @unchecked Sendable {
    var title: String
    /// Timed from the start of the clip, music included.
    var words: [ClipPlan.Word]
    /// The sound wave, each bar from 0 to 1.
    var bars: [CGFloat]
    var length: Double
    var mood: ClipMood
    var slides: ClipSlides?
    /// A small line at the bottom that says whose voice it is, when it is not the person's own.
    var note: String? = nil

    static func bars(_ voice: [Float]) -> [CGFloat] {
        let count = 56
        let levels = ClipAudio.levels(voice, step: max(1, (voice.count + count - 1) / count))
        let top = max(levels.max() ?? 0, 0.0001)
        return levels.map { CGFloat(($0 / top).squareRoot()) }
    }

    /// The picture that stands for the clip until it is played.
    func still(scale: CGFloat) -> UIImage? {
        guard let picture = ClipPicture(self, scale: scale), let canvas = ClipPicture.canvas(scale: scale) else { return nil }
        picture.draw(at: picture.stillTime, in: canvas)
        return canvas.makeImage().map { UIImage(cgImage: $0) }
    }
}

/// Makes the files of one clip: the video, with its sound, and a still for the Feed.
enum ClipRenderer {
    struct Files: Equatable, Sendable { var video: URL, still: URL }

    enum Problem: LocalizedError {
        case video, pictures
        var errorDescription: String? { self == .pictures ? "The pictures for this clip could not be drawn." : "The video could not be made." }
    }

    /// The quick part: finds the words, cuts, and writes the finished sound to `sound`.
    static func compose(_ spec: ClipSpec, title: String, recording: URL, transcript: TimedTranscript, sound: URL, slides: ClipSlides? = nil) throws -> ClipScore {
        let source = try AVAudioFile(forReading: recording)
        let duration = Double(source.length) / source.processingFormat.sampleRate
        let plan = try ClipPlan.make(spec.quotes, transcript: transcript, duration: duration) { part in
            ClipAudio.loudness(try ClipAudio.read(recording, from: part.start, to: part.end), offset: part.start)
        }
        let voice = ClipAudio.join(try plan.cuts.map { try ClipAudio.read(recording, from: $0.start, to: $0.end) })
        let mix = ClipAudio.mix(voice: voice, music: ClipAudio.music(spec.mood))
        try ClipAudio.write(mix, to: sound)
        return ClipScore(title: title, words: plan.words.map { ClipPlan.Word(text: $0.text, start: $0.start + ClipAudio.intro) },
                         bars: ClipScore.bars(mix.voice), length: Double(mix.left.count) / ClipAudio.rate, mood: spec.mood, slides: slides)
    }

    static let computerVoice = "Told back by SlowClaw with a computer voice"

    /// The quick part of a clip that a computer voice tells: `lines` are the sound files of its quotes, one per picture.
    static func tell(_ spec: ClipSpec, title: String, lines: [URL], sound: URL, slides: ClipSlides?) throws -> ClipScore {
        let (voice, times) = ClipAudio.line(up: try lines.map { try ClipAudio.read($0) })
        let mix = ClipAudio.mix(voice: voice, music: ClipAudio.music(spec.mood))
        try ClipAudio.write(mix, to: sound)
        let at = times.map { ClipPlan.Cut(start: $0.start + ClipAudio.intro, end: $0.end + ClipAudio.intro) }
        var slides = slides
        slides?.starts = at.enumerated().map { $0 == 0 ? 0 : $1.start - 0.25 }
        return ClipScore(title: title, words: zip(spec.quotes, at).flatMap { ClipPlan.spread($0, from: $1.start, to: $1.end) },
                         bars: ClipScore.bars(mix.voice), length: Double(mix.left.count) / ClipAudio.rate, mood: spec.mood, slides: slides, note: computerVoice)
    }

    /// The same for a picture story that nobody speaks over: each picture stays as long as its words take to read. `texts` are those words.
    static func silent(title: String, texts: [String], images: [UIImage], mood: ClipMood, sound: URL) throws -> ClipScore {
        var starts: [Double] = [], length = 0.0
        for text in texts { starts.append(length); length += ClipPlan.reading(text) }
        length += 1
        try ClipAudio.write(ClipAudio.tune(ClipAudio.music(mood), length: length), to: sound)
        return ClipScore(title: title, words: [], bars: [], length: length, mood: mood, slides: ClipSlides(images: images, cues: [], starts: starts))
    }

    /// The slow part: draws every frame. `name` is what the video is called when shared. `folder` must exist.
    static func film(_ score: ClipScore, sound: URL, folder: URL, name: String, progress: @Sendable (Double) -> Void = { _ in }) async throws -> Files {
        let files = Files(video: folder.appendingPathComponent(name + ".mp4"), still: folder.appendingPathComponent("still.jpg"))
        guard let picture = ClipPicture(score) else { throw Problem.video }
        let silent = folder.appendingPathComponent("silent.mp4")
        defer { try? FileManager.default.removeItem(at: silent) }
        try score.still(scale: 1)?.jpegData(compressionQuality: 0.85)?.write(to: files.still)
        try await draw(picture, to: silent, progress: progress)
        try await combine(video: silent, audio: sound, to: files.video)
        return files
    }

    private static func draw(_ picture: ClipPicture, to url: URL, progress: @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = Int(ClipPicture.size.width), height = Int(ClipPicture.size.height), fps = ClipPicture.framesPerSecond
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate(length: picture.length)],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Problem.video }
        writer.startSession(atSourceTime: .zero)
        let frames = max(1, Int(picture.length * Double(fps)))
        var last: (moment: ClipPicture.Moment, buffer: CVPixelBuffer)?
        do {
            for frame in 0..<frames {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? Problem.video }
                    try await Task.sleep(nanoseconds: 3_000_000)
                }
                let time = Double(frame) / Double(fps), moment = picture.moment(at: time)
                try autoreleasepool {
                    let buffer: CVPixelBuffer
                    // Nothing moved since the last frame: use its picture again.
                    if let last, last.moment == moment { buffer = last.buffer } else {
                        guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? Problem.video }
                        var made: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                        guard let new = made else { throw Problem.video }
                        CVPixelBufferLockBaseAddress(new, [])
                        defer { CVPixelBufferUnlockBaseAddress(new, []) }
                        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(new), width: width, height: height, bitsPerComponent: 8,
                                                      bytesPerRow: CVPixelBufferGetBytesPerRow(new), space: CGColorSpaceCreateDeviceRGB(),
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                        else { throw Problem.video }
                        picture.draw(at: time, in: context)
                        buffer = new
                    }
                    last = (moment, buffer)
                    guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                    else { throw writer.error ?? Problem.video }
                }
                if frame % 15 == 0 { progress(Double(frame) / Double(frames)) }
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Problem.video }
    }

    /// Long clips get a little less, so that every clip stays under the 50 MB limit for publishing.
    static func bitRate(length: Double) -> Int { min(5_000_000, Int(36_000_000 * 8 / max(length, 1))) }

    /// Puts the sound under the pictures without encoding either again.
    private static func combine(video: URL, audio: URL, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let composition = AVMutableComposition()
        for (file, type) in [(video, AVMediaType.video), (audio, .audio)] {
            let asset = AVURLAsset(url: file)
            guard let track = try await asset.loadTracks(withMediaType: type).first,
                  let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Problem.video }
            let range = try await track.load(.timeRange)
            try target.insertTimeRange(range, of: track, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { throw Problem.video }
        export.shouldOptimizeForNetworkUse = true
        try await export.export(to: url, as: .mp4)
    }
}
