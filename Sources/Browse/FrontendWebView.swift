import SwiftUI
import WebKit

/// A generated document gets its own ephemeral view. It never becomes a
/// browser tab or receives Browse's page scripts, extensions or native tools.
struct FrontendWebView: NSViewRepresentable {
    let html: String
    let picking: Bool
    let selected: String?
    var zoom: CGFloat = 1
    var offerLink: ((URL) -> Void)? = nil
    let picked: (String, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeWebView(links: offerLink != nil)
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.picker.offerLink = offerLink
        if abs(web.pageZoom - zoom) > 0.001 { web.pageZoom = zoom }
        context.coordinator.show(html, in: web)
        context.coordinator.picker.update(picking: picking, selected: selected, picked: picked)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.picker.detach()
        web.stopLoading()
        web.pauseAllMediaPlayback()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let picker = FrontendPicker()
        private var source: String?
        private var ready = false

        func makeWebView(links: Bool) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            config.allowsAirPlayForMediaPlayback = false
            config.mediaTypesRequiringUserActionForPlayback = .all
            // WebRTC peer connections don't use CSP's connect-src. Remove
            // them before the document's first script, including in frames.
            let noPeers = """
            for (const key of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
                Object.defineProperty(window, key, {value: undefined, configurable: false, writable: false})
            }
            """
            config.userContentController.addUserScript(WKUserScript(
                source: noPeers, injectionTime: .atDocumentStart, forMainFrameOnly: false
            ))
            let web = WKWebView(frame: .zero, configuration: config)
            picker.install(in: web, links: links)
            web.navigationDelegate = self
            web.uiDelegate = self
            web.allowsLinkPreview = false

            // Install the resource filter before any generated content loads.
            let rules = """
            [
                {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
                {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},
                {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}
            ]
            """
            guard let store = WKContentRuleListStore.default() else {
                web.loadHTMLString("Preview unavailable. Couldn’t block external resources.", baseURL: nil)
                return web
            }
            store.compileContentRuleList(
                forIdentifier: "browse-frontend-preview", encodedContentRuleList: rules
            ) { [weak self, weak web] list, _ in
                guard let self, let web else { return }
                guard let list else {
                    web.loadHTMLString("Preview unavailable. Couldn’t block external resources.", baseURL: nil)
                    return
                }
                web.configuration.userContentController.add(list)
                self.ready = true
                if let source = self.source { self.load(source, in: web) }
            }
            return web
        }

        func show(_ html: String, in web: WKWebView) {
            guard html != source else { return }
            source = html
            if ready { load(html, in: web) }
        }

        private func load(_ html: String, in web: WKWebView) {
            // srcdoc inherits the outer document's policy. Only inline code
            // runs, in an opaque origin without forms, popups or downloads.
            let escaped = html.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
            let page = """
            <!doctype html>
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none';
                script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:;
                media-src data:; frame-src about:; form-action 'none'; worker-src 'none'">
            <meta http-equiv="x-dns-prefetch-control" content="off">
            <style>body{margin:0}iframe{display:block;width:100%;height:100vh;border:0}</style>
            <iframe sandbox="allow-scripts" allow="geolocation 'none'; camera 'none'; microphone 'none'"
                title="Frontend preview" srcdoc="\(escaped)"></iframe>
            """
            web.loadHTMLString(page, baseURL: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let frame = action.targetFrame, !action.shouldPerformDownload,
                  action.request.url?.absoluteString == (frame.isMainFrame ? "about:blank" : "about:srcdoc")
            else { return decisionHandler(.cancel) }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
            completionHandler(nil)
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }
    }
}
