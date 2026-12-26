import WebKit

@main struct PreviewTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let preview = FrontendWebView.Coordinator()
        let web = preview.makeWebView(links: true)
        var offered: URL?
        preview.picker.offerLink = { offered = $0 }
        web.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        precondition(!web.configuration.websiteDataStore.isPersistent)
        // The page world must never see the isolated picker bridge.
        let observe = "window.events=[]; addEventListener('message', e => events.push(e.origin+' '+e.data))"
        web.configuration.userContentController.addUserScript(WKUserScript(
            source: observe, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        let html = """
        <!doctype html>
        <style>button{font-size:23px}</style>
        <button onclick="parent.postMessage(this.textContent+' '+getComputedStyle(this).fontSize,'*')">A &amp; B</button>
        <a href="https://example.org/">Link</a>
        <script>
        function report(s) {parent.postMessage(s, '*')}
        document.querySelector('button').click()
        document.querySelector('a').click()
        try {parent.document.body.innerHTML = 'Replaced'} catch {report('isolated')}
        try {localStorage.a = 'test'} catch {report('no storage')}
        if (!window.RTCPeerConnection && !window.webkitRTCPeerConnection) report('no peers')
        if (!window.webkit?.messageHandlers?.frontendPick && !window.updatePicker) report('no picker bridge')
        addEventListener('securitypolicyviolation', e => report(e.effectiveDirective))
        fetch('http://127.0.0.1:1/test').catch(() => {})
        new Image().src = 'http://127.0.0.1:1/image'
        const literal = '"></iframe><p>Outside</p>'
        </script>
        """
        func events() async throws -> [String] {
            try await web.evaluateJavaScript("window.events || []") as? [String] ?? []
        }
        func waitFor(_ expected: String) async throws {
            for _ in 0..<70 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if try await events().contains(expected) { return }
            }
            let received = try await events()
            let body = try await web.evaluateJavaScript("document.body.innerHTML") as? String ?? ""
            fputs("Missing \(expected). Received \(received). Body \(body)\n", stderr)
            exit(1)
        }
        preview.show(html, in: web)
        try await waitFor("null A & B 23px")
        try await waitFor("null isolated")
        try await waitFor("null no storage")
        try await waitFor("null no peers")
        try await waitFor("null no picker bridge")
        try await waitFor("null img-src")
        try await waitFor("null connect-src")
        let children = try await web.evaluateJavaScript("document.body.children.length") as? Int
        precondition(children == 1)
        _ = try await web.evaluateJavaScript("window.events.push('retained')")
        preview.show(html, in: web)
        try await Task.sleep(nanoseconds: 300_000_000)
        let unchanged = try await events()
        precondition(unchanged.contains("retained"))
        precondition(offered == nil, "Generated scripts cannot offer a link on the reader’s behalf")

        // Even when armed, a page script cannot choose an element for the user.
        var picked = false
        preview.picker.update(picking: true, selected: nil) { _, _ in picked = true }
        preview.show("""
            <!doctype html><button onclick="parent.postMessage('script click','*')">Test</button>
            <script>
            const button = document.querySelector('button')
            const timer = setInterval(() => {
                if (getComputedStyle(button).cursor !== 'crosshair') return
                clearInterval(timer)
                button.click()
            }, 25)
            </script>
            """, in: web)
        try await waitFor("null script click")
        precondition(!picked)
        preview.picker.update(picking: false, selected: nil) { _, _ in }
        print("PASS picker stays isolated and ignores synthetic clicks")

        preview.show("<script>parent.postMessage('updated','*')</script>", in: web)
        try await waitFor("null updated")
        preview.picker.detach()
        print("PASS frontend preview runs inline code, blocks external resources and keeps state across redraws")
    }
}
