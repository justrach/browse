import Foundation

/// A single text fragment in a source link. Range and multi-directive
/// fragments are left to WebKit, as are ordinary section anchors.
struct EvidenceLink {
    let page: URL
    let passage: String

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
