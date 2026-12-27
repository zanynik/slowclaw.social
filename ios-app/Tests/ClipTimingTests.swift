import AVFoundation
import UIKit
import XCTest
@testable import SlowClaw

/// Temporary measurement, never merged: where does the time of a voice clip go?
final class ClipTimingTests: XCTestCase {
    private func ms(_ label: String, runs: Int = 1, _ body: () throws -> Void) rethrows {
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<runs { try body() }
        print(String(format: "TIMING %@: %.2f ms each (%d runs)", label, (CFAbsoluteTimeGetCurrent() - start) * 1000 / Double(runs), runs))
    }

    private func noise(_ seconds: Double, rate: Double) -> [Float] {
        var x: UInt64 = 1
        return (0..<Int(seconds * rate)).map { i in
            x = x &* 6364136223846793005 &+ 1442695040888963407
            let speech = (Double(i) / rate).truncatingRemainder(dividingBy: 0.5) < 0.38
            return Float(Int64(bitPattern: x) >> 40) / Float(1 << 23) * (speech ? 0.1 : 0.001)
        }
    }

    func testAudioFormats() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rate = 48_000.0, minute = noise(60, rate: rate)
        let kinds: [(String, String, [String: Any])] = [
            ("AAC m4a", "m4a", [AVFormatIDKey: kAudioFormatMPEG4AAC]),
            ("Apple Lossless m4a", "m4a", [AVFormatIDKey: kAudioFormatAppleLossless, AVEncoderBitDepthHintKey: 16]),
            ("uncompressed caf", "caf", [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]),
        ]
        for (n, kind) in kinds.enumerated() {
            let url = folder.appendingPathComponent("\(n).\(kind.1)")
            try autoreleasepool {
                let file = try AVAudioFile(forWriting: url, settings: kind.2.merging([AVSampleRateKey: rate, AVNumberOfChannelsKey: 1]) { a, _ in a },
                                           commonFormat: .pcmFormatFloat32, interleaved: false)
                let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(minute.count)))
                b.frameLength = b.frameCapacity
                for i in 0..<minute.count { b.floatChannelData![0][i] = minute[i] }
                for _ in 0..<10 { try file.write(from: b) }
            }
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
            print("TIMING size of 10 minutes, \(kind.0): \(size / 1000) kB")
            // Five cuts of 6 seconds, spread over the recording, as a clip needs them.
            try ms("read 5 cuts of 6 s, \(kind.0)", runs: 5) {
                for k in 0..<5 { _ = try ClipAudio.read(url, from: Double(k) * 110 + 20, to: Double(k) * 110 + 26) }
            }
        }
    }

    func testStages() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A clip of 30 seconds: 70 words.
        let text = (0..<70).map { ["people", "wonder", "about", "the", "illusion", "of", "separation"][$0 % 7] }
        let words = text.enumerated().map { ClipPlan.Word(text: $1, start: 0.7 + Double($0) * 0.4) }
        let raw = noise(28, rate: ClipAudio.rate)
        ms("listen (28 s)") { _ = ClipAudio.loudness(raw, offset: 0) }
        ms("load music") { _ = ClipAudio.music(.calm) }
        let music = ClipAudio.music(.calm)
        ms("mix (28 s)") { _ = ClipAudio.mix(voice: raw, music: music) }
        let mix = ClipAudio.mix(voice: raw, music: music)
        try ms("write sound") { try ClipAudio.write(mix, to: folder.appendingPathComponent("s.m4a")) }
        let length = Double(mix.left.count) / ClipAudio.rate
        print("TIMING clip length \(length) s, \(Int(length * 30)) frames")

        for (w, h) in [(1080, 1920), (720, 1280)] {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            let buffer = try XCTUnwrap(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.scaleBy(x: CGFloat(w) / 1080, y: CGFloat(h) / 1920)
            for (name, w2, title) in [("everything", words, "What is separation?"), ("without the words", [], "What is separation?"), ("background and wave", [], "")] {
                let picture = try XCTUnwrap(ClipPicture(title: title, words: w2, voice: mix.voice, length: length, mood: .calm))
                var t = 0.0
                ms("draw \(w)x\(h), \(name)", runs: 60) { t += length / 60; picture.draw(at: t, in: context) }
            }
            // What a cached layer would cost: putting a finished full-size picture down.
            let finished = try XCTUnwrap(context.makeImage())
            ms("copy a finished \(w)x\(h) picture", runs: 60) { context.draw(finished, in: CGRect(x: 0, y: 0, width: 1080, height: 1920)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])

            for codec in [AVVideoCodecType.h264, .hevc] {
                let url = folder.appendingPathComponent("\(w)-\(codec.rawValue).mp4")
                let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: w, AVVideoHeightKey: h])
                input.expectsMediaDataInRealTime = false
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
                writer.add(input)
                guard writer.startWriting() else { print("TIMING \(codec.rawValue) not available"); continue }
                writer.startSession(atSourceTime: .zero)
                let start = CFAbsoluteTimeGetCurrent()
                for frame in 0..<120 {
                    while !input.isReadyForMoreMediaData, writer.status == .writing { try await Task.sleep(nanoseconds: 1_000_000) }
                    guard writer.status == .writing else { break }
                    adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
                }
                input.markAsFinished()
                await writer.finishWriting()
                print(String(format: "TIMING encode %dx%d %@: %.2f ms a frame, ok %d", w, h, codec.rawValue, (CFAbsoluteTimeGetCurrent() - start) * 1000 / 120, writer.status == .completed ? 1 : 0))
            }
        }
    }
}
