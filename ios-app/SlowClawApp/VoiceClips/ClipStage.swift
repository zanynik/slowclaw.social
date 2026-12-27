import AVFoundation
import SwiftUI

/// Plays a clip that has no video yet: its finished sound, with the frames drawn as they are heard.
/// Tap to pause and go on.
struct ClipStage: UIViewRepresentable {
    let score: ClipScore
    let player: AVPlayer
    let ended: () -> Void

    func makeUIView(context: Context) -> StageView { StageView(score: score, player: player, ended: ended) }
    func updateUIView(_ view: StageView, context: Context) { view.ended = ended }
    static func dismantleUIView(_ view: StageView, coordinator: ()) { view.finish() }

    final class StageView: UIView {
        var ended: () -> Void
        private let player: AVPlayer
        private let painter: ClipPainter?
        private var link: CADisplayLink?
        private var observer: NSObjectProtocol?
        private var isDrawing = false
        private let paused = UIImageView(image: UIImage(systemName: "play.circle.fill",
                                                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 60)))

        init(score: ClipScore, player: AVPlayer, ended: @escaping () -> Void) {
            self.player = player
            self.ended = ended
            painter = ClipPainter(score)
            super.init(frame: .zero)
            layer.contentsGravity = .resizeAspect
            paused.tintColor = .white
            paused.contentMode = .center
            paused.isHidden = true
            paused.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(paused)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
            isAccessibilityElement = true
            accessibilityLabel = score.title
            accessibilityHint = "Pauses or goes on"
            accessibilityTraits = .startsMediaSession
            observer = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ended() }
            }
        }

        required init?(coder: NSCoder) { nil }

        /// A display link keeps its target alive, so it only exists while the view is on screen.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate()
            link = nil
            guard window != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func finish() {
            link?.invalidate()
            link = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        @objc private func tapped() {
            if player.timeControlStatus == .paused { player.play() } else { player.pause() }
        }

        @objc private func tick() {
            paused.isHidden = player.timeControlStatus != .paused
            let time = player.currentTime().seconds
            // A frame that is still being drawn is not waited for: the next one is on time again.
            guard let painter, !isDrawing, time.isFinite else { return }
            isDrawing = true
            painter.paint(max(0, time)) { [weak self] image in
                guard let self else { return }
                if let image { self.layer.contents = image }
                self.isDrawing = false
            }
        }
    }
}

/// Draws the frames away from the main thread, one at a time.
final class ClipPainter: @unchecked Sendable {
    private let picture: ClipPicture
    private let canvas: CGContext
    private let queue = DispatchQueue(label: "slowclaw.clip-stage", qos: .userInteractive)
    private var last: ClipPicture.Moment?

    init?(_ score: ClipScore) {
        guard let picture = ClipPicture(score, scale: ClipPicture.screenScale), let canvas = ClipPicture.canvas(scale: ClipPicture.screenScale) else { return nil }
        self.picture = picture
        self.canvas = canvas
    }

    /// Calls back with nil when nothing changed since the last frame.
    func paint(_ time: Double, done: @escaping @MainActor (CGImage?) -> Void) {
        queue.async { [self] in
            let image = image(at: time)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(image) } }
        }
    }

    private func image(at time: Double) -> CGImage? {
        let moment = picture.moment(at: time)
        guard moment != last else { return nil }
        last = moment
        return autoreleasepool {
            picture.draw(at: time, in: canvas)
            return canvas.makeImage()
        }
    }
}
