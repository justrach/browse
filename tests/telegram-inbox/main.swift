import AppKit
import WebKit

@MainActor @main struct Checks {
    nonisolated static let inbox = "https://mail.google.com/mail/u/0/#inbox"

    static func main() async throws {
        alarm(30)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        precondition(TelegramInbox.canRead(URL(string: inbox)))
        precondition(TelegramInbox.canRead(URL(string: "https://mail.google.com/mail/u/2/?tab=rm#inbox")))
        for url in [
            "http://mail.google.com/mail/u/0/#inbox", "https://mail.google.com.attacker.invalid/mail/u/0/#inbox",
            "https://mail.google.com:444/mail/#inbox", "https://name@mail.google.com/mail/#inbox",
            "https://mail.google.com/mail/u/0/#inbox/thread", "https://mail.google.com/mail/u/0/#sent",
            "https://mail.google.com/mail/u/0/#inbox?compose=draft", "https://mail.google.com/mail/u/0/",
            "https://mail.google.com/chat/#inbox", "https://mail.google.com/mail/u/%30/#inbox"
        ] { precondition(!TelegramInbox.canRead(URL(string: url)), url) }
        print("PASS Inbox requires the exact HTTPS origin, mailbox path and inbox view")

        // All documents are local fixtures with no network resources or persistent data.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1050, height: 800), configuration: configuration)
        func load(_ html: String, at address: String = inbox) async throws {
            let page = """
            <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <style>td {max-width:300px; white-space:nowrap; overflow:hidden}</style>
            <div role="main"><table class="F cf zt"><tbody>\(html)</tbody></table></div>
            """
            web.loadHTMLString(page, baseURL: URL(string: address))
            repeat { try await Task.sleep(for: .milliseconds(30)) } while web.isLoading
        }
        func expect(_ reason: TelegramInbox.Failure) async throws {
            do {
                _ = try await TelegramInbox.read(web)
                fatalError("Unexpected inbox data")
            } catch let error as TelegramInbox.Failure { precondition(error == reason) }
        }
        let row = """
        <tr class="zA zE"><td class="yX xY"><div class="yW"><span class="zF" email="EXCLUDED">Alice</span></div></td>
        <td class="xY"><span class="bog"><b>Friday</b> report</span>
        <span class="y2">Read this <span hidden>EXCLUDED</span><a href="https://example.invalid">EXCLUDED</a>
        https://example.invalid/EXCLUDED</span><span>EXCLUDED</span></td>
        <td class="xW"><span title="EXCLUDED">10:00</span></td></tr>
        """
        let seen = row.replacingOccurrences(of: "zA zE", with: "zA yO")
        let secret = row.replacingOccurrences(of: "Alice", with: "EXCLUDED")
        let hidden = ["hidden", "aria-hidden=true", "style='display:none'", "style='visibility:hidden'",
                      "style='opacity:0'", "style='position:absolute;left:-3000px'"].map {
            secret.replacingOccurrences(of: "<tr ", with: "<tr \($0) ")
        }.joined()
        try await load(seen + hidden + row)
        let json = try await TelegramInbox.read(web)
        let rows = try JSONDecoder().decode([[String: String]].self, from: Data(json.utf8))
        precondition(rows == [["sender":"Alice", "subject":"Friday report", "snippet":"Read this", "time":"10:00"]], json)
        print("PASS Only rendered unread rows contribute visible list fields, excluding other content and links")
        try await load(String(repeating: row.replacingOccurrences(of: "Friday", with: String(repeating: "F", count: 400)), count: 15))
        let many = try await TelegramInbox.read(web)
        let items = try JSONDecoder().decode([[String: String]].self, from: Data(many.utf8))
        precondition(items.count == 10 && items.first?["subject"]?.count == 180)
        try await load(seen + hidden)
        try await expect(.noUnread)
        try await load("")
        try await expect(.unreadable)
        try await load(row, at: "https://example.invalid/mail/u/0/#inbox")
        try await expect(.notInbox)
        print("PASS Row and field limits, no unread, missing list and wrong site fail safely")
    }
}
