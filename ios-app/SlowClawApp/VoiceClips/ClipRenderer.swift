import AVFoundation
import UIKit

/// Draws one frame of a voice clip: a slow, soft background, the title, the words that are being
/// said, and the sound wave filling up. 1080 × 1920, for Reels, Shorts and Stories.
struct ClipPicture {
    static let size = CGSize(width: 1080, height: 1920)
    static let framesPerSecond = 30

    let title: String
    let pages: [[ClipPlan.Word]]
    let length: Double
    private let bars: [CGFloat]
    private let look: Look
    /// The background is drawn small and enlarged: it is all blur, and this keeps rendering quick.
    private let small: CGContext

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
    init?(title: String, words: [ClipPlan.Word], voice: [Float], length: Double, mood: ClipMood) {
        guard let small = CGContext(data: nil, width: 270, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        self.small = small
        self.title = title
        self.pages = ClipPlan.pages(words)
        self.length = length
        look = .of(mood)
        let count = 56
        let levels = ClipAudio.levels(voice, step: max(1, (voice.count + count - 1) / count))
        let top = max(levels.max() ?? 0, 0.0001)
        bars = levels.map { CGFloat(($0 / top).squareRoot()) }
    }

    func draw(at time: Double, in context: CGContext) {
        let size = Self.size
        context.interpolationQuality = .medium
        background(time)
        if let image = small.makeImage() { context.draw(image, in: CGRect(origin: .zero, size: size)) }

        // UIKit text wants the origin at the top left.
        context.saveGState()
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext(); context.restoreGState() }

        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        NSAttributedString(string: title, attributes: [
            .font: UIFont.systemFont(ofSize: 44, weight: .semibold), .foregroundColor: look.accent, .paragraphStyle: centred,
        ]).draw(with: CGRect(x: 110, y: 270, width: size.width - 220, height: 170),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        words(time)
        wave(time)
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

    private func words(_ time: Double) {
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
        let box = CGSize(width: Self.size.width - 180, height: 860)
        var frame = CGRect.zero
        // The largest size that fits.
        for points in stride(from: 96, through: 48, by: -8) {
            let font = UIFont.systemFont(ofSize: CGFloat(points), weight: .bold)
            text.addAttributes([.font: font, .paragraphStyle: style], range: NSRange(location: 0, length: text.length))
            frame = text.boundingRect(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let longest = page.map { ($0.text as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            if frame.height <= box.height, longest <= box.width { break }
        }
        text.draw(with: CGRect(x: 90, y: 930 - frame.height / 2, width: box.width, height: ceil(frame.height) + 4),
                  options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    private func wave(_ time: Double) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let left = 140.0, width = Self.size.width - 280, step = width / Double(bars.count), middle = 1500.0
        for (i, level) in bars.enumerated() {
            let height = max(8, level * 110)
            let played = Double(i) / Double(bars.count) <= time / length
            context.setFillColor(played ? look.accent.cgColor : UIColor.white.withAlphaComponent(0.25).cgColor)
            let bar = CGRect(x: left + Double(i) * step + step * 0.2, y: middle - height / 2, width: step * 0.6, height: height)
            context.addPath(UIBezierPath(roundedRect: bar, cornerRadius: step * 0.3).cgPath)
            context.fillPath()
        }
    }
}

/// Makes the files of one clip: the video, with its sound, and a still for the Feed.
enum ClipRenderer {
    struct Files: Equatable, Sendable { var video: URL, still: URL }

    enum Problem: LocalizedError {
        case video
        var errorDescription: String? { "The video could not be made." }
    }

    /// `name` is what the files are called when shared. `folder` must exist.
    static func render(_ spec: ClipSpec, title: String, recording: URL, transcript: TimedTranscript,
                       folder: URL, name: String, progress: @Sendable (Double) -> Void = { _ in }) async throws -> Files {
        let files = Files(video: folder.appendingPathComponent(name + ".mp4"), still: folder.appendingPathComponent("still.jpg"))
        let source = try AVAudioFile(forReading: recording)
        let duration = Double(source.length) / source.processingFormat.sampleRate

        // Find the passages, listen to them for silences, then settle the cuts.
        let rough = try ClipPlan.make(spec.quotes, transcript: transcript, duration: duration)
        let quiet = try rough.cuts.flatMap { ClipAudio.quiet(try ClipAudio.read(recording, from: $0.start, to: $0.end), offset: $0.start) }
        let plan = try ClipPlan.make(spec.quotes, transcript: transcript, duration: duration, quiet: quiet.sorted { $0.start < $1.start })
        let voice = ClipAudio.join(try plan.cuts.map { try ClipAudio.read(recording, from: $0.start, to: $0.end) })
        let mix = ClipAudio.mix(voice: voice, music: ClipAudio.music(spec.mood))
        let sound = folder.appendingPathComponent("sound.m4a")
        defer { try? FileManager.default.removeItem(at: sound) }
        try ClipAudio.write(mix, to: sound)
        try Task.checkCancellation()

        let length = Double(mix.left.count) / ClipAudio.rate
        let words = plan.words.map { ClipPlan.Word(text: $0.text, start: $0.start + ClipAudio.intro) }
        guard let picture = ClipPicture(title: title, words: words, voice: mix.voice, length: length, mood: spec.mood) else { throw Problem.video }
        let silent = folder.appendingPathComponent("silent.mp4")
        defer { try? FileManager.default.removeItem(at: silent) }
        try await draw(picture, to: silent, still: files.still, progress: progress)
        try await combine(video: silent, audio: sound, to: files.video)
        return files
    }

    private static func draw(_ picture: ClipPicture, to url: URL, still: URL, progress: @Sendable (Double) -> Void) async throws {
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
        // The still shows the first words lit up.
        let stillFrame = min(frames - 1, Int(((picture.pages.first?.last?.start ?? 1) + 0.1) * Double(fps)))
        do {
            for frame in 0..<frames {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? Problem.video }
                    try await Task.sleep(nanoseconds: 3_000_000)
                }
                try autoreleasepool {
                    guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? Problem.video }
                    var made: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                    guard let buffer = made else { throw Problem.video }
                    CVPixelBufferLockBaseAddress(buffer, [])
                    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                    else { throw Problem.video }
                    picture.draw(at: Double(frame) / Double(fps), in: context)
                    if frame == stillFrame, let image = context.makeImage() {
                        try UIImage(cgImage: image).jpegData(compressionQuality: 0.85)?.write(to: still)
                    }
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
