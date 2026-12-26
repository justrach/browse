import Foundation

private func check(_ ok: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !ok() {
        fputs("FAIL line \(line): \(message)\n", stderr)
        exit(1)
    }
}

@main struct Checks {
    static func main() throws {
        let id = "0123456789abcdef0123456789abcdef"
        let folder = ProcessInfo.processInfo.environment["BROWSE_TEST_VIEW_ROOT"]!
        let path = folder + "/" + id + ".html"
        let file = URL(fileURLWithPath: path)
        if CommandLine.arguments.last == "production" {
            check(ChatArtifact(link: file) == nil, "Ignore the override outside test worlds")
            print("PASS Snapshot folder override requires a test world")
            return
        }

        let marker = "[Rendered view](\(path)) — saved."
        guard let item = ChatArtifact(metadata: ["kind": "html", "id": id, "path": path]) else {
            return check(false, "Accept the graff/view metadata")
        }
        check(item.id == id && item.url == file, "Rebuild the local URL from its ID")
        check(ChatArtifact(id: id) == item, "Restore a saved ID")
        for bad in ["", "../" + id, id.uppercased(), String(repeating: "z", count: 32), id + "0"] {
            check(ChatArtifact(id: bad) == nil, "Reject malformed IDs")
        }
        check(ChatArtifact(output: marker) == item, "Recognize a saved tool result")
        for link in [file, URL(string: path)!, URL(string: "file://localhost" + path)!] {
            check(ChatArtifact(link: link) == item, "Recognize local links from Markdown")
        }
        let rich = try AttributedString(markdown: "[Guide](\(file.path(percentEncoded: true)))")
        check(rich.runs.compactMap(\.link).compactMap(ChatArtifact.init(link:)) == [item],
              "Follow the slash path produced by the transcript parser")
        print("PASS ACP metadata, legacy markers and local Markdown links identify the same view")

        check(ChatArtifact(output: "quoted " + marker) == nil, "Ignore quoted markers")
        check(ChatArtifact(output: "[Rendered view](\(path)") == nil, "Require a closing delimiter")
        check(ChatArtifact(metadata: ["kind": "html", "id": "other", "path": path]) == nil, "Reject mismatched IDs")
        check(ChatArtifact(metadata: ["kind": "mcp_app", "id": id, "path": path]) == nil, "Keep app snapshots separate")
        for destination in [
            "https://localhost" + path, "file://example.org" + path, "file://user@localhost" + path,
            "//localhost" + path, "file://localhost:12" + path, path + "?open", path + "#fragment", path + "/",
            path + ".txt", folder + "/" + id.uppercased() + ".html", folder + "/short.html",
            folder + "/../" + id + ".html", folder + "/nested/" + id + ".html",
            folder + "/%2e%2e/" + id + ".html", "/tmp/" + id + ".html",
        ] {
            check(ChatArtifact(link: URL(string: destination)!) == nil, "Reject \(destination)")
        }
        print("PASS Only matching local HTML snapshot paths are recognized")

        let files = FileManager.default
        let fragment = "<h1>Guide</h1>\n<script>document.title='Guide'</script>"
        check(item.readHTML() == nil, "Handle deleted snapshots")
        try Data(fragment.utf8).write(to: file)
        check(item.readHTML() == fragment, "Read the HTML verbatim")
        let limit = 1024 * 1024
        try Data(repeating: 65, count: limit).write(to: file)
        check(item.readHTML()?.utf8.count == limit, "Accept the full tool limit")
        for invalid in [Data(), Data("  \n".utf8), Data([0xff]), Data(repeating: 65, count: limit + 1)] {
            try invalid.write(to: file)
            check(item.readHTML() == nil, "Reject empty, invalid and oversized content")
        }
        try files.removeItem(at: file)
        let other = file.deletingLastPathComponent().appendingPathComponent("other.html")
        try Data(fragment.utf8).write(to: other)
        try files.createSymbolicLink(at: file, withDestinationURL: other)
        check(item.readHTML() == nil, "Refuse symlinks")
        try files.removeItem(at: file)
        try files.linkItem(at: other, to: file)
        check(item.readHTML() == nil, "Refuse hard links")
        try files.removeItem(at: file)
        try files.createDirectory(at: file, withIntermediateDirectories: false)
        check(item.readHTML() == nil, "Refuse non-regular files")
        print("PASS Reading is bounded and restricted to regular UTF-8 files without links")
    }
}
