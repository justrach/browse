import Foundation

/// A single text fragment in a source link. Range and multi-directive
/// fragments are left to WebKit, as are ordinary section anchors.
struct EvidenceLink {
    let page: URL
    let passage: String

    /// A saved selection can span paragraphs. Use the start of the first
    /// line for Find, without ever putting the user's words into the URL.
    init?(page: URL, selection: String) {
        guard ["http", "https"].contains(page.scheme?.lowercased() ?? ""),
              page.host()?.isEmpty == false, page.user == nil, page.password == nil,
              let first = selection.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isNewline).first else { return nil }
        let text = first.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let quote = String(text.prefix(320)).trimmingCharacters(in: .whitespaces)
        guard !quote.isEmpty, quote.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        self.page = page
        passage = quote
    }

    init?(_ url: URL) {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host?.isEmpty == false, parts.user == nil, parts.password == nil,
              let fragment = parts.percentEncodedFragment,
              let marker = fragment.range(of: ":~:text=") else { return nil }
        let encoded = fragment[marker.upperBound...]
        guard encoded.utf8.count <= 3_072, !encoded.contains(","),
              !encoded.contains("&"), !encoded.contains(":~:"),
              let text = String(encoded).removingPercentEncoding,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let quote = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !quote.isEmpty, quote.count <= 320 else { return nil }
        let anchor = fragment[..<marker.lowerBound]
        guard !anchor.contains(":~:") else { return nil }
        parts.percentEncodedFragment = anchor.isEmpty ? nil : String(anchor)
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        guard let page = parts.url else { return nil }
        self.page = page
        passage = quote
    }
}
