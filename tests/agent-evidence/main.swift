import SwiftUI

// Exercise the real citation parser and styling without opening a window or a page.
enum Palette {
    static let accent = Color.blue
    static let ink = Color.primary
    static let muted = Color.secondary
    static let hairline = Color.gray
    static let wash = Color.gray.opacity(0.1)
}

private func check(_ ok: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !ok() {
        fputs("FAIL line \(line): \(message)\n", stderr)
        exit(1)
    }
}

private func url(_ value: String) -> URL {
    guard let url = URL(string: value) else { fatalError("Invalid fixture URL: \(value)") }
    return url
}

@main struct Checks {
    static let page = "https://www.example.org/guide?q=one%20two&lang=en"
    static let first = page + "#:~:text=ships%20in%20two%20days"
    static let second = page + "#:~:text=returns%20%28free%29%20%7C%20exchanges"

    static func fragments() {
        let simple = EvidenceLink(url(first))
        check(simple?.page.absoluteString == page, "only remove the text directive")
        check(simple?.passage == "ships in two days", "decode the exact quote")

        check(EvidenceLink(url("https://example.org#:~:text=hello"))?.page.absoluteString == "https://example.org/",
              "match a root document as WebKit commits it")
        let section = page + "#delivery%20terms"
        let escaped = EvidenceLink(url(section + ":~:text=%20C++%20%20%26%20caf%C3%A9%2C%20%2520%20"))
        check(escaped?.page.absoluteString == section, "retain the query and encoded section anchor")
        check(escaped?.passage == "C++ & café, %20", "decode once, preserve plus and punctuation, fold spaces")
        let limit = String(repeating: "x", count: 320)
        check(EvidenceLink(url("http://example.org/#:~:text=" + limit))?.passage == limit, "allow 320 characters")

        let excerpt = EvidenceLink(page: url(section), selection: " \n C++\t&  café, %20\nNext paragraph.")
        check(excerpt?.page.absoluteString == section, "keep a selected passage out of the source URL")
        check(excerpt?.passage == "C++ & café, %20", "find the first line literally, without percent decoding")
        check(EvidenceLink(page: url(page), selection: limit + "…")?.passage == limit, "bound local Find queries")
        check(EvidenceLink(page: url(page), selection: " \n ") == nil, "no empty Find query")
        check(EvidenceLink(page: url("file:///guide"), selection: "words") == nil, "local files keep normal navigation")

        for address in [
            page, page + "#delivery", page + "&q=:~:text=query",
            page + "#:~:other=x:~:text=quote",
            "file:///guide#:~:text=local", "browse-seek://10#:~:text=seek",
            "/guide#:~:text=relative", "https:///#:~:text=hostless",
            "https://user@example.org/#:~:text=user", "https://u:p@example.org/#:~:text=credentials",
        ] {
            check(EvidenceLink(url(address)) == nil, "unsupported destination \(address)")
        }
        for payload in [
            "", "%20%20", "%FF", "a%00b", "a%0Ab", "a%09b",
            "start,end", "prefix-,start", "start,-suffix", "one&text=two", "one:~:text=two",
            limit + "x", String(repeating: "%F0%9F%8C%8D", count: 257),
        ] {
            check(EvidenceLink(url(page + "#:~:text=" + payload)) == nil, "unsupported quote \(payload.prefix(24))")
        }
    }

    static func citations() throws {
        let prefix = "Ships soon. [Delivery](\(first))\n"
        let suffix = "Returns accepted. ([Source](\(second)))\nAgain. [Repeat](\(first))"
        // Simulate the unfinished link at the end of a streamed answer.
        let partial = Citations.mark(prefix + "Returns accepted. ([Source](")
        check(partial.sources.map(\.url) == [url(first)], "do not number unfinished links")
        let marked = Citations.mark(prefix + suffix)
        check(marked.sources.map(\.url) == [url(first), url(second)], "one source for each distinct passage")
        check(marked.sources.map(\.number) == [1, 2], "number by first appearance")
        check(marked.sources.map(\.title) == ["Delivery", "example.org"], "retain the first label, fall back to the host")
        check(marked.sources.last.flatMap { EvidenceLink($0.url) }?.passage == "returns (free) | exchanges",
              "escaped Markdown delimiters survive citation rewriting")
        let marker = Citations.marker
        let expected = """
        Ships soon.[\(marker)1](\(first))
        Returns accepted.[\(marker)2](\(second))
        Again.[\(marker)1](\(first))
        """
        check(marked.text == expected, "markers link to the exact destination and consume enclosing parentheses")
        check(Citations.mark(prefix + suffix).sources == marked.sources, "cache hits retain the same sources")

        let rich = try AttributedString(markdown: marked.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let styled = Citations.style(rich, size: 13)
        check(String(styled.characters) == "Ships soon.1\nReturns accepted.2\nAgain.1", "hide the marker only")
        check(styled.runs.compactMap(\.link) == [url(first), url(second), url(first)], "styling retains all three destinations")

        let ordinary = Citations.mark("See this. [\(page)](\(page)#intro)\nMore. [More](\(page)#end)\nExact. [Quote](\(first))")
        check(ordinary.sources.map(\.url) == [url(page + "#intro"), url(first)],
              "ordinary anchors still share a source, independent of the exact quote")
        check(ordinary.sources.first?.title == "example.org", "use the host for a URL label")

        let balanced = page + "#:~:text=abc(FAQ)"
        let literal = Citations.mark("Details. [Guide](\(balanced))")
        check(literal.sources.map(\.url) == [url(balanced)], "balanced parentheses must not truncate the chip URL")
        check(literal.text == "Details.[\(marker)1](\(balanced))", "preserve balanced parentheses in the inline URL")
    }

    static func groups() throws {
        let a = "[Shipping](\(first))", b = "[Returns](\(second))"
        for gap in [" · ", ", ", " ", "", "\u{a0}"] {
            let result = Citations.mark("Terms apply. \(a)\(gap)\(b)")
            check(result.sources.map(\.url) == [url(first), url(second)], "collect both sources with separator '\(gap)'")
            let rich = try AttributedString(markdown: result.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            let styled = Citations.style(rich, size: 13)
            check(String(styled.characters) == "Terms apply.1,\u{202f}2", "adjacent numbers must not read as 12")
            check(styled.runs.compactMap(\.link) == [url(first), url(second)], "each footnote opens its exact passage")
        }
        let result = Citations.mark("Terms apply. (\(a), \(b) · \(a))")
        check(result.sources.count == 2 && result.text.hasSuffix("](\(first))"), "grouped repeats reuse cards and consume parentheses")
        let anchors = Citations.mark("Sections. [Intro](\(page)#intro) · [End](\(page)#end)")
        check(anchors.sources.count == 1 && anchors.text.contains("](\(page)#end)"), "share a page card while retaining each anchor")
        for text in ["See \(a) \(b)", "1. \(a), \(b)", "- \(a) · \(b)", "More. \(a) · \(b) are linked.", "See (\(a)) for terms.",
                     "`Terms. \(a) · \(b)`", "| Terms. \(a) · \(b) |"] {
            let marked = Citations.mark(text)
            check(marked.sources.isEmpty && marked.text == text, "keep prose, list links, code and tables intact")
        }
    }

    static func untouched() {
        let unchanged = """
        Read [the guide](\(first)) for details.
        1. [Standalone link](\(first))
        | Item | Source |
        |---|---|
        | Shipping | Two days. [Guide](\(first)) |
        | Returns | See [the policy](\(second)) |
        ```md
        In code. [Guide](\(first))
        ```
        $$
        In math. [Guide](\(second))
        $$
        """
        let result = Citations.mark(unchanged)
        check(result.text == unchanged && result.sources.isEmpty, "preserve inline links, tables, code and math")
    }

    static func main() throws {
        fragments()
        try citations()
        try groups()
        untouched()
        print("PASS evidence fragments, source numbering, link destinations, labels and Markdown exclusions")
    }
}
