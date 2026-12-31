import UIKit
import WebKit

/// Draws an agent's SVG picture into a UIImage, so it can be shown and shared like a photo.
/// Painted pictures that it names are put in from this iPhone (`MadeFiles`). The SVG is checked first (`SVGCheck`); the web view runs no JavaScript, keeps no data,
/// and refuses every load except the page itself, so nothing leaves the phone.
@MainActor
final class SVGRaster: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var finished: CheckedContinuation<Bool, Never>?

    static func render(_ svg: String) async -> UIImage? {
        guard SVGCheck.isSafe(svg) else { return nil }
        // Upright pictures (quote cards) are narrower, so they do not take twice the memory.
        let width: CGFloat = SVGCheck.aspect(svg) < 1 ? 540 : 960
        let r = SVGRaster()
        return await r.draw(svg, width: width)
    }

    private func draw(_ svg: String, width: CGFloat) async -> UIImage? {
        let height = (width / max(0.2, SVGCheck.aspect(svg))).rounded()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: CGRect(x: -20_000, y: 0, width: width, height: height), configuration: config)
        web.navigationDelegate = self
        web.isUserInteractionEnabled = false
        web.isOpaque = false
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        // A web view draws reliably only while it is in a window; keep it far off screen.
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        window?.addSubview(web)
        webView = web
        defer { web.removeFromSuperview(); webView = nil }

        let painted = !MadeFiles.names(in: svg).isEmpty
        let html = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=\(Int(width)), initial-scale=1">
        <style>html,body{margin:0;padding:0;background:transparent}svg{display:block;width:\(Int(width))px;height:\(Int(height))px}</style>
        </head><body>\(MadeFiles.filled(svg))</body></html>
        """
        let loaded = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            finished = c
            web.loadHTMLString(html, baseURL: nil)
        }
        guard loaded else { return nil }
        // A painted picture still has to be unpacked.
        try? await Task.sleep(nanoseconds: painted ? 350_000_000 : 150_000_000)
        let snap = WKSnapshotConfiguration()
        snap.rect = CGRect(x: 0, y: 0, width: width, height: height)
        snap.afterScreenUpdates = true
        return try? await web.takeSnapshot(configuration: snap)
    }

    private func finish(_ ok: Bool) {
        finished?.resume(returning: ok)
        finished = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Only the page itself; never a link, a frame or anything from the network.
        action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
}
