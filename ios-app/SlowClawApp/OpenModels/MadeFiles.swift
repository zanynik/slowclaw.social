import CryptoKit
import UIKit

/// Painted pictures and spoken lines, as files beside the lists of the app. A drawing is text and stands in the piece itself.
/// A painted picture is far larger, so the piece only names it by its SHA-256, as an image that no browser would load:
/// `frame`. `SVGCheck` allows exactly that, and `SVGRaster` puts the file in when it draws. The same form goes to the commons
/// (supabase/migrations/20261231030000_painted_pictures.sql).
enum MadeFiles {
    enum Kind: String { case picture = "jpg", voice = "mp3" }

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SlowClaw", isDirectory: true).appendingPathComponent("made", isDirectory: true)
    /// Pictures of other people's pieces. iOS may clear them.
    private static let seen = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("SeenPictures", isDirectory: true)

    static func name(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Keeps a file and returns its name.
    static func save(_ data: Data, _ kind: Kind) throws -> String {
        try write(data, kind, in: folder)
    }

    private static func write(_ data: Data, _ kind: Kind, in folder: URL) throws -> String {
        let name = Self.name(data)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name + "." + kind.rawValue), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return name
    }

    static func url(_ name: String, _ kind: Kind) -> URL? {
        [folder, seen].map { $0.appendingPathComponent(name + "." + kind.rawValue) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func data(_ name: String, _ kind: Kind) -> Data? { url(name, kind).flatMap { try? Data(contentsOf: $0) } }

    // MARK: - Pictures in a drawing

    /// A painted picture as the ground that words are set on.
    static func frame(_ name: String) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1080 1350\">\(image(name))</svg>"
    }

    private static func image(_ name: String) -> String { "<image href=\"picture:\(name)\" width=\"1080\" height=\"1350\"/>" }
    private static let pattern = #"<image href="picture:([0-9a-f]{64})" width="1080" height="1350"/>"#

    /// The painted pictures that a drawing names.
    static func names(in svg: String) -> [String] {
        guard svg.contains("picture:"), let find = try? NSRegularExpression(pattern: pattern) else { return [] }
        return find.matches(in: svg, range: NSRange(svg.startIndex..., in: svg)).compactMap { Range($0.range(at: 1), in: svg).map { String(svg[$0]) } }
    }

    /// The drawing without them, for the check that forbids every other image.
    static func plain(_ svg: String) -> String {
        svg.contains("picture:") ? svg.replacingOccurrences(of: pattern, with: "", options: .regularExpression) : svg
    }

    /// With the files put in. Where one is missing, a dark ground keeps the words readable.
    static func filled(_ svg: String) -> String {
        names(in: svg).reduce(svg) { svg, name in
            let there = data(name, .picture).map { "<image href=\"data:image/jpeg;base64,\($0.base64EncodedString())\" width=\"1080\" height=\"1350\"/>" }
            return svg.replacingOccurrences(of: image(name), with: there ?? "<rect width=\"1080\" height=\"1350\" fill=\"#1c2b38\"/>")
        }
    }

    /// Brings the pictures of a published piece that are not on this iPhone. Whoever runs the server can see that it was asked for.
    static func fetch(for svg: String, piece: String) async {
        for name in names(in: svg) where url(name, .picture) == nil {
            guard let url = URL(string: "\(CloudSync.projectURL)/functions/v1/commons-picture/\(piece)/\(name).jpg"),
                  let (data, answer) = try? await URLSession.shared.data(from: url), (answer as? HTTPURLResponse)?.statusCode == 200,
                  Self.name(data) == name else { continue }
            _ = try? write(data, .picture, in: seen)
        }
    }

    // MARK: - Making and tidying

    /// Cut to 4:5 and made small. What matters is in the lower half, so it is cut at the top.
    static func portrait(_ data: Data) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 100, image.size.height > 100 else { return nil }
        let size = CGSize(width: 880, height: 1100), scale = max(size.width / image.size.width, size.height / image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.72) { _ in
            image.draw(in: CGRect(x: (size.width - w) / 2, y: size.height - h, width: w, height: h))
        }
    }

    /// Removes files that no piece uses any more. A new one is left alone, because its piece may not be saved yet.
    static func tidy(keeping used: Set<String>, in folder: URL = MadeFiles.folder, now: Date = Date()) {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            guard !used.contains(file.deletingPathExtension().lastPathComponent),
                  let made = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, now.timeIntervalSince(made) > 86_400 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
