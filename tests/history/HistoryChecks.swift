import Foundation

@MainActor
enum Store {
    static var folder: URL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HISTORY_TEST_DIR"]!, isDirectory: true)
    static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    static func quarantine(_ url: URL) { try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("bad")) }
}
@MainActor
final class Sync {
    static let shared = Sync()
    nonisolated static let device = "harness"
    func nudge() {}
    func forgotAll() {}
    func forgot(_ keys: [String]) {}
}

@main
struct HistoryChecks {
    @MainActor static func main() async throws {
        try FileManager.default.createDirectory(at: Store.folder, withIntermediateDirectories: true)
        let file = Store.file("history.json")
        try? FileManager.default.removeItem(at: file)
        if ProcessInfo.processInfo.environment["HISTORY_BENCH"] == "1" {
            benchmarkRetitle()
            return
        }
        try await checkVisitLimit(file)
        let engines = Engine.allCases.map { $0.template(custom: "") }
        let url = URL(string: "https://www.google.com/search?q=How%20to%20Use%20SwiftUI")!
        let first = History()
        first.record(url, title: "Google")
        let matching = first.searches(for: "how swift", engines: engines, limit: 4)
        precondition(matching == ["How to Use SwiftUI"], "matching/display: \(matching)")
        try await waitForWrite(file)
        let reopened = History()
        let recent = reopened.searches(for: "", engines: engines, limit: 5)
        precondition(recent == ["How to Use SwiftUI"], "persist/reload: \(recent)")
        let host = URL(string: "https://github.com")!
        let rows = [Suggestion(key: "github.com", title: "GitHub", url: host, kind: .visited),
                    Suggestion(key: "github.com", title: "", url: host, kind: .searched)]
        precondition(Set(rows.map(\.id)).count == 2, "suggestion IDs collide")
        reopened.forget()
        let cleared = reopened.searches(for: "", engines: engines, limit: 5)
        precondition(cleared.isEmpty, "clear leaves cached searches: \(cleared)")

        // Single-letter exact host-label ranking & inline completion ("x" -> "x.com").
        let nav = History()
        nav.record(URL(string: "https://xpericheck.com/device/G3116")!, title: "XperiCheck")
        nav.record(URL(string: "https://xpericheck.com/device/G3116")!, title: "XperiCheck")
        nav.record(URL(string: "https://x.com/home")!, title: "Home / X")
        let xOffers = nav.suggestions(for: "x", limit: 5, engines: engines)
        precondition(xOffers.first?.key == "x.com", "expected x.com first for 'x', got \(xOffers.map(\.key))")
        precondition(nav.completion(for: "x", among: xOffers) == ".com", "expected '.com' completion for visited x.com")

        // Unvisited built-in (.known) sites must NOT trigger 1-character inline completion.
        let unvisitedOnly = [Suggestion(key: "youtube.com", title: "YouTube", url: URL(string: "https://youtube.com")!, kind: .known)]
        precondition(nav.completion(for: "y", among: unvisitedOnly) == nil, "1-char completion must ignore unvisited .known sites")

        checkRetitle()
        print("PASS: record/extract, persistence/reload at and above cap, display casing, ID uniqueness, clear invalidates search cache, 1-char visited domain completion, recent titles")
    }

    // History coalesces writes. Wait for the atomic write instead of relying
    // on a fixed delay on a busy CI runner.
    static func waitForWrite(_ file: URL) async throws {
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: file.path) { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        preconditionFailure("history was not saved")
    }

    @MainActor static func checkVisitLimit(_ file: URL) async throws {
        let history = History()
        let now = Date()
        for i in 0..<History.kept {
            history.take(URL(string: "https://news.test/\(i)")!, title: "Page \(i)", count: 2,
                         last: now.addingTimeInterval(-Double(i)))
        }
        history.settle()
        try await waitForWrite(file)
        let saved = History().everything()
        precondition(saved.count == History.kept && saved == history.everything())
        try FileManager.default.removeItem(at: file)

        // The new page is more recent, but the pages seen twice rank higher.
        history.take(URL(string: "https://news.test/once")!, title: "Once", count: 1, last: now)
        history.settle()
        try await waitForWrite(file)
        precondition(history.synced().count == History.kept + 1)
        precondition(History().everything() == saved, "The least valuable visit should be omitted on disk only")
        try FileManager.default.removeItem(at: file)
    }

    @MainActor static func checkRetitle() {
        let history = History()
        let pages = (0..<10).map { URL(string: "https://news.test/article/\($0)")! }
        let base = Date()
        for (i, url) in pages.enumerated() {
            history.take(url, title: "Page \(i)", count: 3, last: base.addingTimeInterval(Double(i)))
        }
        let home = URL(string: "https://news.test/")!
        history.take(home, title: "", count: 1, last: base.addingTimeInterval(10))
        var expected = history.recent()
        precondition(expected.count == 8 && expected[2].url == pages[7])
        history.retitle(pages[0], "Older")
        precondition(history.recent() == expected)
        let row = expected[2]
        expected[2] = History.Trace(key: row.key, title: "Updated", url: row.url, last: row.last, count: row.count)
        history.retitle(pages[7], "Updated")
        precondition(history.recent() == expected, "A new title must preserve order and visit metadata")
        history.retitle(home, "News")
        precondition(history.recent().first?.url == home, "The first title makes a bare domain visible")
        precondition(history.recent() == Array(history.everything().prefix(8)))
    }

    // HISTORY_BENCH=1 tests/history.sh measures the menu read after each title change.
    @MainActor static func benchmarkRetitle() {
        let history = History()
        for i in 0..<10_000 {
            history.take(URL(string: "https://news.test/\(i)")!, title: "Page \(i)", count: 1,
                         last: Date(timeIntervalSince1970: Double(i)))
        }
        let latest = history.recent()[0].url
        let updates = 200
        var samples: [Double] = []
        for round in 0...7 {
            let start = DispatchTime.now().uptimeNanoseconds
            for i in 0..<updates {
                let title = "Unread \(i)"
                history.retitle(latest, title)
                precondition(history.recent().first?.title == title)
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if round > 0 { samples.append(Double(elapsed) / 1_000 / Double(updates)) }
        }
        print("10,000 visits, µs per retitle and recent read, median \(samples.sorted()[3]), samples \(samples)")
    }
}
