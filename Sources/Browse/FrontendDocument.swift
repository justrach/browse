import Darwin
import Foundation

/// A reference into one generated document. Keep only its structure, never
/// form values, text, or a copy of the live DOM.
struct FrontendTarget: Codable, Equatable {
    let revision: UUID
    let selector: String
    let viewport: Int

    init?(revision: UUID, selector: String, viewport: Int) {
        guard (1...32_768).contains(viewport), !selector.isEmpty, selector.utf8.count <= 768,
              selector.range(of: #"[^a-zA-Z0-9_*.:#>() -]"#, options: .regularExpression) == nil else { return nil }
        self.revision = revision
        self.selector = selector
        self.viewport = viewport
    }

    var parent: Self? {
        guard let separator = selector.range(of: " > ", options: .backwards) else { return nil }
        return Self(revision: revision, selector: String(selector[..<separator.lowerBound]), viewport: viewport)
    }
}

/// Only a finished reply with one complete page can replace the preview.
/// Preserve the source for export, including line endings and script literals.
enum FrontendDocument {
    private static let sizeLimit = 512 * 1024

    static func title(in html: String) -> String? {
        guard let open = html.range(of: "<title>", options: .caseInsensitive),
              let close = html[open.upperBound...].range(of: "</title>", options: .caseInsensitive)
        else { return nil }
        let words = html[open.upperBound..<close.lowerBound].prefix(128).split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// A requested preview can also elicit a question or an explanation.
    /// Only fold the stream once it actually starts an HTML document.
    static func startsPage(_ text: String) -> Bool {
        let prefix = String(text.prefix(256))
        return prefix.range(of: #"(?i)\A\s*(?:`{3,}[ \t]*html[ \t]*\R\s*)?(?:<!doctype\s+html\b|<html(?:\s|>))"#,
                            options: .regularExpression) != nil
    }

    static func html(in reply: String) -> String? {
        guard reply.utf8.count <= sizeLimit else { return nil }
        var source = reply[...]
        let fences = reply.split(whereSeparator: \.isNewline).filter {
            $0.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("```")
        }
        if !fences.isEmpty {
            guard fences.count == 2 else { return nil }
            let opening = fences[0].trimmingCharacters(in: .whitespaces)
            let marker = opening.prefix(while: { $0 == "`" })
            guard opening.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased() == "html",
                  fences[1].trimmingCharacters(in: .whitespaces) == marker else { return nil }
            source = reply[fences[0].endIndex..<fences[1].startIndex]
        }

        let page = source.trimmingCharacters(in: .whitespacesAndNewlines)
        // Check the envelope only. WebKit handles the markup inside it.
        let opening = #"(?i)\A(?:<!doctype\s+html(?:\s[^>]*)?>\s*)?<html(?:\s[^>]*)?>"#
        guard let start = page.range(of: opening, options: .regularExpression),
              let end = page.range(of: #"(?i)</html\s*>"#, options: .regularExpression),
              start.upperBound <= end.lowerBound, end.upperBound == page.endIndex else { return nil }
        return page
    }

    /// Resolve only the file named by the turn's completed writes. Never
    /// search the directory, follow links, or open a path supplied in prose.
    static func writtenPage(_ paths: [String], in folder: URL, from start: Date, through end: Date) -> String? {
        let prefix = folder.path + "/"
        var names = Set<String>()
        for path in paths where path.lowercased().hasSuffix(".html") {
            let name = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            guard !name.contains("/"), !name.contains("\0"), !name.hasPrefix(".") else { return nil }
            names.insert(name)
        }
        guard names.count == 1, let name = names.first, end >= start else { return nil }
        let dir = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= sizeLimit else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        let until = end.timeIntervalSince1970
        // Chat dates saved as ISO 8601 lose fractional seconds.
        guard modified >= start.timeIntervalSince1970,
              modified <= until || (until.rounded(.down) == until && modified < until + 1),
              let data = try? file.read(upToCount: sizeLimit + 1), data.count == info.st_size,
              let source = String(data: data, encoding: .utf8) else { return nil }
        return html(in: source)
    }
}

/// The HTML itself already lives in the chat. Only the open workspace needs
/// a parsed copy, so switching conversations never carries the preview along.
struct FrontendSession {
    var html: String?
    let revision: UUID?
    var inline = false
    // A preview can stay open during normal conversation. Only the dedicated
    // editor keeps requesting a new document on every turn.
    var designNext = false
    var requestsPage: Bool { !inline || designNext }
    var missingDocument = false
    var picking = false
    var target: FrontendTarget?

    static func prompt(_ brief: String, target: FrontendTarget? = nil) -> String {
        var instructions = """
        For this message only, build or revise the web page described below for Browse's frontend preview. Return one complete, \
        self-contained HTML document in a single fenced ```html block, from <!doctype html> through </html>. \
        For changes, return the entire updated document and preserve the rest of the design. Include a \
        viewport meta tag, responsive inline CSS and working inline JavaScript. Use system fonts, inline SVG \
        or data images and local sample data. The preview blocks external resources, storage, navigation \
        and form submissions. Use in-memory state. Do this in the reply only. Do not use tools, write \
        files, run commands, start servers or publish anything.
        """
        if let target {
            instructions += """


            Focus this change on the element selected in the last complete page at a preview width of \(target.viewport) CSS pixels. \
            Use the CSS path `\(target.selector)` as a location hint only. Preserve unrelated elements and other instances unless asked.
            """
        }
        return instructions + "\n\n" + brief
    }
}
