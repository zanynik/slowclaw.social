import AVFoundation
import UIKit
import UniformTypeIdentifiers

/// "Share → SlowClaw" for recordings. iOS hands an app that only declares file types one file at a
/// time; a share extension gets everything that was selected. It puts the files in `SharedInbox`,
/// says how many it saved and closes. The app does the rest when it opens.
final class ShareViewController: UIViewController {
    private let spinner = UIActivityIndicatorView(style: .large)
    private let label = UILabel()
    private let button = UIButton(configuration: .borderedProminent())

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        button.setTitle("Done", for: .normal)
        button.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        button.isHidden = true

        let stack = UIStackView(arrangedSubviews: [spinner, label, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
        Task { await saveAll() }
    }

    private func saveAll() async {
        let recordings: [(NSItemProvider, String)] = (extensionContext?.inputItems ?? [])
            .compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] }
            .compactMap { provider in
                provider.registeredTypeIdentifiers
                    .first { UTType($0)?.conforms(to: .audio) == true }
                    .map { (provider, $0) }
            }
        guard !recordings.isEmpty else {
            return finish("SlowClaw found no recording it can save.", closing: false)
        }
        spinner.startAnimating()
        var saved = 0
        for (index, recording) in recordings.enumerated() {
            label.text = recordings.count == 1 ? "Saving…" : "Saving \(index + 1) of \(recordings.count)…"
            if await Self.save(recording.0, type: recording.1) { saved += 1 }
        }
        if saved == recordings.count {
            finish("Saved \(saved) \(saved == 1 ? "recording" : "recordings"). Open SlowClaw to see \(saved == 1 ? "it" : "them").",
                   closing: true)
        } else {
            finish("Saved \(saved) of \(recordings.count) recordings. Please share the missing ones again.", closing: false)
        }
    }

    private static func save(_ provider: NSItemProvider, type: String) async -> Bool {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: copy) }
        let file: URL? = await withCheckedContinuation { done in
            // iOS deletes its file as soon as this closure returns, so it is copied inside.
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                done.resume(returning: url.flatMap { url in
                    let to = copy.appendingPathComponent(url.lastPathComponent)
                    do {
                        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: url, to: to)
                        return to
                    } catch { return nil }
                })
            }
        }
        guard let file else { return false }
        let made = await recordingDate(file)
        return await Task.detached {
            (try? SharedInbox.add(file, name: file.lastPathComponent, recordedAt: made)) != nil
        }.value
    }

    /// The handed-over file can carry today's date. The recording knows when it was made.
    private static func recordingDate(_ file: URL) async -> Date {
        let current = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        guard let item = try? await AVURLAsset(url: file).load(.creationDate),
              let made = try? await item.load(.dateValue),
              made < current, made.timeIntervalSince1970 > 0 else { return current }
        return made
    }

    private func finish(_ text: String, closing: Bool) {
        spinner.stopAnimating()
        label.text = text
        button.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: text)
        guard closing else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            close()
        }
    }

    private var closed = false
    private func close() {
        guard !closed else { return }
        closed = true
        extensionContext?.completeRequest(returningItems: nil)
    }
}
