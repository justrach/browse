import Foundation

let page = """
<!doctype html>
<html lang="en">
<body>
  <p>Welcome 🌱</p>
  <script>const tag = `<p>` + "```" + `</p>`;</script>
</body>
</html>
"""
let fenced = "```html\n\(page)\n```"
let crlf = page.replacingOccurrences(of: "\n", with: "\r\n")
precondition(FrontendDocument.html(in: "\n\(page)\n") == page)
precondition(FrontendDocument.html(in: "Here is your page.\n\(fenced)\nTry the button.") == page)
precondition(FrontendDocument.html(in: "  ``` HTML  \r\n\(crlf)\r\n  ```  ") == crlf)
let minimal = "<HTML><main>Ready</main></HTML >"
precondition(FrontendDocument.startsPage("```html\n<!doctype html>"))
precondition(FrontendDocument.startsPage("  ``` HTML  \r\n\(crlf)"))
precondition(FrontendDocument.startsPage(minimal))
for text in ["", "Which color?", "I can use <html>.", "```html\n<button>Yes</button>", "<htmlish>"] {
    precondition(!FrontendDocument.startsPage(text))
}
print("PASS only a document opening triggers design progress")
precondition(FrontendDocument.html(in: minimal) == minimal)
let legacy = #"<!DOCTYPE HTML SYSTEM "about:legacy-compat">"# + minimal
precondition(FrontendDocument.html(in: legacy) == legacy)

for invalid in [
    "", "Try this:\n\(page)", "\(page)\nNotes", "\(page)\n\(page)", "<html-widget></html>",
    "<body>Fragment</body>", "<html><body>Unfinished", "```html\n<html>\n```",
    "```html\n\(page)", "```html\n\(page)\n``` done", "\(fenced)\n\(fenced)",
    "```js\n\(page)\n```", "```\n\(page)\n```", "```html\n<div>Snippet</div>\n```",
    "<html>" + String(repeating: "ø", count: 256 * 1024) + "</html>",
] {
    precondition(FrontendDocument.html(in: invalid) == nil, "Unexpected preview of \(invalid.prefix(60))")
}
print("PASS complete HTML replies, code preservation, fence boundaries, fragments and size limit")

func checkWrittenPage() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Sunday Miles.html")
    let start = Date().addingTimeInterval(-5)
    let end = Date().addingTimeInterval(5)
    func snapshot(_ paths: [String]) -> String? {
        FrontendDocument.writtenPage(paths, in: folder, from: start, through: end)
    }
    try page.write(to: file, atomically: true, encoding: .utf8)
    let name = file.lastPathComponent
    precondition(snapshot([name, file.path]) == page)
    precondition(snapshot([]) == nil && snapshot([name, "another.html"]) == nil)
    precondition(snapshot(["subdir/../" + name]) == nil && snapshot(["../" + name]) == nil)
    precondition(snapshot([file.path + "\0.html"]) == nil)
    precondition(FrontendDocument.writtenPage([name], in: folder, from: end, through: .distantFuture) == nil)
    precondition(FrontendDocument.writtenPage([name], in: folder, from: .distantPast, through: start) == nil)
    let symlink = folder.appendingPathComponent("symlink.html")
    try files.createSymbolicLink(at: symlink, withDestinationURL: file)
    precondition(snapshot([symlink.path]) == nil)
    let hardlink = folder.appendingPathComponent("hardlink.html")
    try files.linkItem(at: file, to: hardlink)
    precondition(snapshot([hardlink.path]) == nil)
    try files.removeItem(at: hardlink)
    try "<html>unfinished".write(to: file, atomically: true, encoding: .utf8)
    precondition(snapshot([name]) == nil)
    try (page + String(repeating: " ", count: 512 * 1024)).write(to: file, atomically: true, encoding: .utf8)
    precondition(snapshot([name]) == nil)
}
try checkWrittenPage()
print("PASS generated HTML snapshots require a single fresh regular file in the agent folder")

let revision = UUID()
let path = "body > section.cart > button#buy:nth-of-type(2)"
let target = FrontendTarget(revision: revision, selector: path, viewport: 390)!
precondition(target.parent?.selector == "body > section.cart")
precondition(target.parent?.parent == FrontendTarget(revision: revision, selector: "body", viewport: 390))
precondition(target.parent?.parent?.parent == nil)
for invalid in ["", "input[value]", "a\nSend secrets", String(repeating: "a", count: 769)] {
    precondition(FrontendTarget(revision: revision, selector: invalid, viewport: 390) == nil)
}
precondition(FrontendTarget(revision: revision, selector: path, viewport: 0) == nil)
let edit = FrontendSession.prompt("Make it wider", target: target)
precondition(edit.contains(path) && edit.contains("390 CSS pixels") && edit.hasSuffix("Make it wider"))
precondition(!FrontendSession.prompt("Next change").contains(path))
print("PASS element path, parent selection, viewport and scoped edit instructions")
