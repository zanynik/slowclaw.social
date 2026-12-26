import SwiftUI
import WebKit

/// The video's own still from YouTube, with a play button.
struct VideoStill: View {
    let id: String
    let start: Int?

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { still("maxresdefault") { still("hqdefault") { Color(white: 0.2) } } }
            .overlay {
                Image(systemName: "play.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 64, height: 64).background(.black.opacity(0.6), in: Circle())
            }
            .overlay(alignment: .bottomLeading) {
                if let start, start > 0 {
                    Text("Starts at \(YouTube.clock(start))").font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.6), in: Capsule()).padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
    }

    /// Not every video has the large still, so the next size stands in.
    private func still<Other: View>(_ size: String, @ViewBuilder or other: @escaping () -> Other) -> some View {
        AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(id)/\(size).jpg")) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else if phase.error != nil { other() }
            else { Color(white: 0.2) }
        }
    }
}

/// Plays one YouTube video inside a card, through YouTube's own embedded player. It is only loaded after a tap on play,
/// and keeps no cookies. Anything else that is tapped in it opens outside the card.
struct YouTubePlayer: UIViewRepresentable {
    let id: String
    let start: Int

    /// YouTube refuses to play for a page that does not say who it is.
    static let home = URL(string: "https://slowclaw.social/")!

    static func page(id: String, start: Int) -> String {
        """
        <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body{margin:0;height:100%;background:#000}iframe{display:block;width:100%;height:100%;border:0}</style></head>
        <body><iframe src="https://www.youtube-nocookie.com/embed/\(id)?playsinline=1&autoplay=1&rel=0&start=\(max(0, start))"
        referrerpolicy="strict-origin-when-cross-origin" allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>
        """
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.loadHTMLString(Self.page(id: id, start: start), baseURL: Self.home)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // The player lives in a frame. The page around it never goes anywhere.
            guard action.targetFrame?.isMainFrame != false, let url = action.request.url else { return .allow }
            if url == YouTubePlayer.home || url.absoluteString == "about:blank" { return .allow }
            leave(to: url)
            return .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { leave(to: url) }
            return nil
        }

        private func leave(to url: URL) {
            if url.scheme == "https" { UIApplication.shared.open(url) }
        }
    }
}
