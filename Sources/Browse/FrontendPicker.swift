import WebKit

/// Lives only in a private content world in the sandboxed preview frame.
/// The generated page has no native message handler in its own world.
@MainActor
final class FrontendPicker: NSObject, WKScriptMessageHandler {
    private static let world = WKContentWorld.world(name: "BrowseFrontendPicker")
    private static let name = "frontendPick"
    private weak var web: WKWebView?
    private var frame: WKFrameInfo?
    private var arm: UUID?
    private var selected: String?
    private var picked: ((String, Int) -> Void)?
    var offerLink: ((URL) -> Void)?

    func install(in web: WKWebView, links: Bool) {
        self.web = web
        let controller = web.configuration.userContentController
        controller.add(self, contentWorld: Self.world, name: Self.name)
        controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: false, in: Self.world))
        if links {
            controller.addUserScript(WKUserScript(source: Self.links, injectionTime: .atDocumentStart,
                                                   forMainFrameOnly: false, in: Self.world))
        }
    }

    func detach() {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: Self.name, contentWorld: Self.world)
        web = nil
        frame = nil
        picked = nil
        offerLink = nil
        arm = nil
    }

    func update(picking: Bool, selected: String?, picked: @escaping (String, Int) -> Void) {
        self.picked = picked
        guard picking != (arm != nil) || selected != self.selected else { return }
        arm = picking ? UUID() : nil
        self.selected = selected
        sync()
    }

    private func sync() {
        guard let web, let frame else { return }
        web.callAsyncJavaScript("window.updatePicker(token, selector)",
            arguments: ["token": arm?.uuidString ?? "", "selector": selected ?? ""],
            in: frame, in: Self.world, completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web, message.webView === web, !message.frameInfo.isMainFrame else { return }
        if message.body as? String == "ready" {
            frame = message.frameInfo
            sync()
            return
        }
        guard let data = message.body as? [String: Any] else { return }
        if let offerLink, let target = data["link"] as? String, target.utf8.count <= 8192,
           let url = URL(string: target), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
           url.host()?.isEmpty == false,
           url.user == nil, url.password == nil {
            offerLink(url)
            return
        }
        guard let arm,
              data["token"] as? String == arm.uuidString,
              let selector = data["selector"] as? String, let width = data["width"] as? Int else { return }
        self.arm = nil
        picked?(selector, width)
    }

    // The preview blocks outside requests before WebKit can delegate them.
    // Relay only a reader's own click for confirmation in the native sheet.
    private static let links = #"""
    (() => {
      if (window === top || parent !== top || location.href !== 'about:srcdoc') return;
      addEventListener('click', event => {
        if (!event.isTrusted || event.button !== 0 || event.defaultPrevented) return;
        const a = event.target.closest?.('a[href]:not([download])');
        if (!a || !['http:', 'https:'].includes(a.protocol)) return;
        event.preventDefault();
        window.webkit.messageHandlers.frontendPick.postMessage({link: a.href});
      });
    })()
    """#

    private static let script = #"""
    (() => {
      if (window === top || parent !== top || location.href !== 'about:srcdoc') return;
      const relay = window.webkit.messageHandlers.frontendPick;
      let token = '', highlight, current;
      const cursor = document.createElement('style');
      cursor.textContent = '* { cursor: crosshair !important }';

      // A paused outline follows scroll, layout and resize without listeners
      // or changing the selected element's inline styles.
      function mark(el) {
        if (el === current) return;
        highlight?.cancel();
        current = el;
        if (!el) return;
        const line = {outline: '3px solid #3478f6', outlineOffset: '-3px',
                      boxShadow: 'inset 0 0 0 9999px rgba(52,120,246,0.10)'};
        highlight = el.animate([line, line], {duration: 1, fill: 'both'});
        highlight.pause();
      }

      function path(el) {
        let selector = '';
        const name = /^[A-Za-z_][A-Za-z0-9_-]{0,39}$/;
        for (; el && el !== document.documentElement; el = el.parentElement) {
          let part = name.test(el.localName) ? el.localName : '*';
          if (name.test(el.id)) part += '#' + el.id;
          else {
            const cls = el.classList[0];
            if (cls && name.test(cls)) part += '.' + cls;
          }
          let n = 1, repeated = false;
          for (let s = el.previousElementSibling; s; s = s.previousElementSibling)
            if (s.localName === el.localName) n++;
          for (let s = el.nextElementSibling; n === 1 && s; s = s.nextElementSibling)
            if (s.localName === el.localName) { repeated = true; break; }
          if (n > 1 || repeated) part += ':nth-of-type(' + n + ')';
          const next = selector ? part + ' > ' + selector : part;
          if (next.length > 768) break;
          selector = next;
        }
        return selector || 'html';
      }

      window.updatePicker = (next, selector) => {
        token = next;
        if (token) (document.head || document.documentElement).append(cursor);
        else cursor.remove();
        const nearby = current?.isConnected && selector && current.closest(selector);
        mark(selector ? nearby || document.querySelector(selector) : null);
      };
      const target = e => e.target.closest('svg') || e.target;
      addEventListener('pointermove', e => {
        if (token && e.isTrusted && e.target instanceof Element) mark(target(e));
      }, true);
      function intercept(e) {
        if (!token || !e.isTrusted || e.button !== 0) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!(e.target instanceof Element)) return;
        // Disabled controls still get pointer events, but no click.
        if (e.type !== 'click' && !(e.type === 'pointerup' && e.target.matches(':disabled'))) return;
        const el = target(e);
        mark(el);
        relay.postMessage({token, selector: path(el), width: innerWidth});
        token = '';
        cursor.remove();
      }
      for (const type of ['pointerdown','mousedown','pointerup','mouseup','click','dragstart'])
        addEventListener(type, intercept, true);
      addEventListener('DOMContentLoaded', () => relay.postMessage('ready'), {once: true});
    })()
    """#
}
