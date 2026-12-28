import WebKit

/// Reads only the inbox list the person approved. No navigation or Gmail API calls.
@MainActor
enum TelegramInbox {
    enum Failure: LocalizedError {
        case notInbox, unreadable, noUnread

        var errorDescription: String? {
            switch self {
            case .notInbox: "Open your Gmail inbox in a regular Browse tab and try again."
            case .unreadable: "Browse couldn’t read the Gmail list. Wait for your inbox to load and try again."
            case .noUnread: "There are no unread messages in the visible part of this inbox."
            }
        }
    }

    static func canRead(_ url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "mail.google.com",
              parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil,
              parts.percentEncodedFragment == "inbox" else { return false }
        return parts.percentEncodedPath.wholeMatch(of: #//mail(?:/u/[0-9]+)?/?/#) != nil
    }

    static func read(_ web: WKWebView) async throws -> String {
        try Task.checkCancellation()
        guard let url = web.url, canRead(url), !web.isLoading else { throw Failure.notInbox }
        let result = try? await web.callAsyncJavaScript(
            script, arguments: ["expected": url.absoluteString], in: nil,
            contentWorld: .world(name: "BrowseTelegramInbox")
        )
        try Task.checkCancellation()
        guard web.url == url, !web.isLoading else { throw Failure.notInbox }
        guard let rows = result as? String, rows.utf8.count <= 32_768 else { throw Failure.unreadable }
        guard rows != "[]" else { throw Failure.noUnread }
        return rows
    }

    // Read only rendered inbox rows, even if the approved tab is in the background.
    // Never use body text, HTML, links, attributes or the contents of an open thread.
    private static let script = #"""
    if (window !== top || location.href !== expected || location.origin !== "https://mail.google.com"
        || location.hash !== "#inbox") return null;
    function visible(node) {
      if (!node || node.closest('[hidden], [aria-hidden="true"]')) return false;
      const rect = node.getBoundingClientRect();
      let left = Math.max(0, rect.left), top = Math.max(0, rect.top);
      let right = Math.min(innerWidth, rect.right), bottom = Math.min(innerHeight, rect.bottom);
      for (let el = node; el; el = el.parentElement) {
        const css = getComputedStyle(el);
        if (css.display === "none" || css.visibility !== "visible" || Number(css.opacity) === 0) return false;
        if (el !== node && (css.overflowX !== "visible" || css.overflowY !== "visible")) {
          const clip = el.getBoundingClientRect();
          if (css.overflowX !== "visible") { left = Math.max(left, clip.left); right = Math.min(right, clip.right); }
          if (css.overflowY !== "visible") { top = Math.max(top, clip.top); bottom = Math.min(bottom, clip.bottom); }
        }
      }
      return right > left && bottom > top;
    }
    function field(row, selector, limit) {
      const node = row.querySelector(selector);
      if (!visible(node)) return "";
      const content = [];
      const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const parent = walker.currentNode.parentElement;
        if (!parent.closest("a, button, script, style, [role=button]") && visible(parent))
          content.push(walker.currentNode.data);
      }
      const text = content.join(" ").replace(/(?:https?:\/\/|www\.|mailto:)\S+/gi, "")
        .replace(/[\u200B-\u200F\u202A-\u202E\u2066-\u2069]/g, "").replace(/\s+/g, " ").trim();
      return Array.from(text).slice(0, limit).join("");
    }
    let found = false;
    const items = [];
    for (const row of document.querySelectorAll('[role="main"] tr.zA')) {
      if (!visible(row)) continue;
      found = true;
      if (!row.classList.contains("zE")) continue;
      const sender = field(row, ".yW", 96);
      const subject = field(row, ".bog", 180);
      if (!sender && !subject) return null;
      items.push({sender, subject, snippet:field(row, ".y2", 280), time:field(row, ".xW", 32)});
      if (items.length === 10) break;
    }
    return found ? JSON.stringify(items) : null;
    """#
}
