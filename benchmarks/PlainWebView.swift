import AppKit
import Metal
import WebKit

// Monitor the isolated Chrome instance from outside the page. Switching to
// another app invalidates a foreground comparison even if Chrome stays visible.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--watch",
   let pid = pid_t(CommandLine.arguments[2]) {
    let workspace = NSWorkspace.shared
    _ = workspace.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { notification in
        let active = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if active?.processIdentifier != pid { exit(1) }
    }
    guard workspace.frontmostApplication?.processIdentifier == pid else { exit(1) }
    FileHandle.standardOutput.write(Data("ready\n".utf8))
    RunLoop.main.run()
    exit(1)
}

// Query the native device in a separate process so the reference web view
// starts without a prewarmed Metal device. WebKit chooses its own renderer.
if CommandLine.arguments.dropFirst().elementsEqual(["--hardware"]) {
    let device = MTLCreateSystemDefaultDevice()
    var info: [String: Any] = [
        "displayAsleep": CGDisplayIsAsleep(CGMainDisplayID()) != 0,
        "webkit": Bundle(for: WKWebView.self).infoDictionary?["CFBundleVersion"] ?? NSNull(),
        "gpu": device?.name as Any,
        "metal3": device?.supportsFamily(.metal3) as Any,
        "metal4": NSNull()
    ]
    #if compiler(>=6.2)
    if #available(macOS 26, *) {
        info["metal4"] = device?.supportsFamily(.metal4) as Any
    }
    #endif
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: info))
    exit(0)
}

guard CommandLine.arguments.count == 2, let url = URL(string: CommandLine.arguments[1]),
      url.scheme == "http", url.host == "127.0.0.1", url.port != nil else {
    fputs("Expected a loopback benchmark URL or --hardware\n", stderr)
    exit(2)
}

// Speedometer moves focus into a succession of iframes. Monitor the native
// window instead of treating a DOM blur as an interruption. Do not evaluate
// anything in the page until its own runner switches to the results section.
@MainActor
final class SpeedometerWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let page: WKWebView
    private let url: URL
    private var scale: CGFloat = 0

    init(window: NSWindow, page: WKWebView, url: URL) {
        self.window = window
        self.page = page
        self.url = url
    }

    private var visible: Bool {
        NSApp.isActive && window.isKeyWindow && window.occlusionState.contains(.visible)
    }

    func start(_ attempts: Int = 30) {
        guard visible else {
            if attempts == 0 { fail("WebKit reference did not take focus") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.start(attempts - 1) }
            return
        }
        scale = window.backingScaleFactor
        window.delegate = self
        page.load(URLRequest(url: url))
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { self.fail("Speedometer timed out") }
        check()
    }

    func windowDidResignKey(_ notification: Notification) { fail("WebKit reference lost focus") }
    func windowDidResize(_ notification: Notification) { fail("WebKit reference resized") }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        if !visible { fail("WebKit reference hidden") }
    }

    private func check() {
        guard visible, window.backingScaleFactor == scale else { fail("WebKit visibility or scale changed") }
        guard page.url?.fragment == "summary" else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.check() }
            return
        }
        page.evaluateJavaScript("""
        JSON.stringify({
            score: Number(document.getElementById('result-number').textContent),
            confidence: document.getElementById('confidence-number').textContent,
            suites: benchmarkClient.suitesCount,
            valid: !!document.querySelector('#summary.valid') && !document.hidden,
            viewport: [innerWidth, innerHeight, devicePixelRatio],
            metrics: benchmarkClient.metrics
        })
        """) { value, error in
            guard let json = value as? String, error == nil else { self.fail("Missing Speedometer results") }
            FileHandle.standardOutput.write(Data((json + "\n").utf8))
            exit(0)
        }
    }

    private func fail(_ message: String) -> Never {
        let result: [String: Any] = ["valid": false, "error": message]
        if let data = try? JSONSerialization.data(withJSONObject: result) {
            FileHandle.standardOutput.write(data + Data([10]))
        }
        exit(1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let speedometer = url.lastPathComponent == "Speedometer3.1" &&
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "startAutomatically" } == true
let rect = NSRect(x: 0, y: 0, width: speedometer ? 1200 : 1000, height: speedometer ? 748 : 680)
let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let page = WKWebView(frame: rect, configuration: config)
window.contentView = page
window.title = "WebKit reference"
window.center()
DispatchQueue.main.async {
    if url.lastPathComponent != "background" {
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(page)
    }
    if speedometer {
        SpeedometerWindow(window: window, page: page, url: url).start()
    } else {
        page.load(URLRequest(url: url))
    }
}
app.run()
