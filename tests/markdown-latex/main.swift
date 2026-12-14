import SwiftUI

enum Palette {
    static let ink = Color.primary
    static let muted = Color.secondary
    static let wash = Color.gray.opacity(0.1)
    static let hairline = Color.gray.opacity(0.2)
    static let ground = Color.white
    static let accent = Color.blue
    static let safe = Color.green
}

enum Agent {
    @MainActor static func rich(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}

enum YouTubeHelper {
    static func linkTimestamps(in text: String) -> String { text }
}

enum Citations {
    struct Source: Identifiable { let id = 0 }
    static func mark(_ text: String) -> (text: String, sources: [Source]) { (text, []) }
    static func style(_ string: AttributedString, size: CGFloat) -> AttributedString { string }
}

struct SourcesRow: View {
    let sources: [Citations.Source]
    var size: CGFloat = 13
    var body: some View { EmptyView() }
}

func check(_ cond: @autoclosure () -> Bool, _ msg: String) {
    if !cond() {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct MarkdownLatexTests {
    @MainActor
    static func checkTableActions() {
        let table = MarkdownTable(headers: ["Model", "Price"], alignments: [.leading, .trailing], rows: [
            ["[Model 10](https://example.org/ten)", "$1,200.00"],
            ["Model 1", "—"],
            ["**Model 2**", "**$9.95**"],
            ["Model 3", "$9.5"],
            ["Model 4", "$9.50"],
            ["Model 5", ""],
            ["Model 6", "N/A"],
        ], size: 13)
        var order = MarkdownTable.Order()
        order.cycle(column: 1)
        check(table.rowIDs(by: order) == [3, 4, 2, 0, 1, 5, 6], "sort prices numerically with missing values last")
        let tsv = table.export(.tsv, order: order, selected: [0, 2])
        check(tsv == "Model\tPrice\nModel 2\t$9.95\nModel 10\t$1,200.00", "copy visible labels in sorted order: \(tsv)")
        let markdown = table.export(.markdown, order: order, selected: [0, 2])
        check(MarkdownParser.parse(markdown) == [
            .table(headers: table.headers, alignments: table.alignments, rows: [table.rows[2], table.rows[0]])
        ], "copy just the selected rows in display order, retaining markup and URLs")
        check(table.rich(table.rows[0][0]).runs.first?.link?.absoluteString == "https://example.org/ten", "cell retains link")
        order.cycle(column: 1)
        check(table.rowIDs(by: order) == [0, 2, 3, 4, 1, 5, 6], "descending sort keeps ties stable and missing values last")
        order.cycle(column: 1)
        check(table.rowIDs(by: order) == Array(0..<7), "third click restores original order")
        order.cycle(column: 0)
        check(table.rowIDs(by: order) == [1, 2, 3, 4, 5, 6, 0], "natural sort uses linked and styled labels")

        let multiline = MarkdownTable(headers: ["Notes"], alignments: [.leading], rows: [["a\tb\nc"]], size: 13)
        let plain = multiline.export(.tsv, order: .init(), selected: [])
        check(plain == "Notes\na b c", "keep tabs and newlines inside one spreadsheet cell: \(plain)")
        let formulas = MarkdownTable(headers: ["=1+1"], alignments: [.leading],
                                     rows: [["  +SUM(A1)"], ["-2+3"], ["@SUM(A1)"], ["-1.25"], ["+4%"]], size: 13)
        check(formulas.export(.tsv, order: .init(), selected: []) == "'=1+1\n'  +SUM(A1)\n'-2+3\n'@SUM(A1)\n-1.25\n+4%",
              "copy formula-like headers and values as text and keep signed numbers numeric")

        let partial = """
        | Option | Change |
        |---|---:|
        | A | 2.9% |
        | - | - |
        | B | −3.5% |
        | C | 2.15% |
        | D |
        """
        guard case .table(let headers, let alignments, let rows) = MarkdownParser.parse(partial).first else {
            check(false, "expected partial table")
            return
        }
        let changes = MarkdownTable(headers: headers, alignments: alignments, rows: rows, size: 13)
        order.cycle(column: 1)
        check(changes.rowIDs(by: order) == [2, 3, 0, 1, 4], "sort signed percentages, preserve dash-only and padded rows")
        check(changes.width(0, in: 240) + changes.width(1, in: 240) >= 216, "fill a narrow pane")
        let plans = MarkdownTable(headers: ["Plan", "Monthly", "Seats", "Included"],
                                  alignments: [.leading, .trailing, .trailing, .leading],
                                  rows: [["A", "$12", "10", "Shared notes"], ["B", "$18", "25", "Unlimited guests"]],
                                  size: 13)
        let sidebarWidth = plans.headers.indices.reduce(CGFloat(24)) { $0 + plans.width($1, in: 370) }
        check(abs(sidebarWidth - 370) < 0.1, "wrap wider cells to keep a four-column comparison visible")
    }

    @MainActor
    static func main() {
        // 1. GFM Table parsing with alignment & escaped pipes
        let mdTable = """
        Here are examples:

        | Example | What to look at | Score |
        |---|:---:|---:|
        | [Ian Silber](https://iansilber.com) | Opens with a 15s game | 10 |
        | `a|b` pipe | Escaped \\| works | 9 |
        """
        let blocks = MarkdownParser.parse(mdTable)
        check(blocks.count == 2, "expected paragraph + table, got \(blocks.count)")
        if case .table(let headers, let aligns, let rows) = blocks[1] {
            check(headers == ["Example", "What to look at", "Score"], "headers mismatch: \(headers)")
            check(aligns == [.leading, .center, .trailing], "aligns mismatch: \(aligns)")
            check(rows.count == 2, "expected 2 rows")
            check(rows[0][0] == "[Ian Silber](https://iansilber.com)", "row 0 col 0 mismatch")
            check(rows[1][0] == "`a|b` pipe", "backtick pipe should not split cell: \(rows[1][0])")
            check(rows[1][1] == "Escaped | works", "escaped pipe should stay in cell: \(rows[1][1])")
            let table = MarkdownTable(headers: headers, alignments: aligns, rows: rows, size: 13)
            let copied = table.export(.markdown, order: .init(), selected: [])
            check(MarkdownParser.parse(copied) == [blocks[1]], "round-trip links, pipes, code and alignment: \(copied)")
        } else {
            check(false, "second block was not .table")
        }
        checkTableActions()

        // 2. Display math blocks ($$...$$ single/multi-line and \[...\])
        let mdMath = """
        Inline $E = mc^2$ and \\(O(n \\log n)\\) costs $5 to $10.

        $$
        \\sum_{i=1}^{n} \\frac{1}{i^2} = \\frac{\\pi^2}{6}
        $$

        \\[ \\sqrt[3]{x^2 + 1} \\]
        """
        let mathBlocks = MarkdownParser.parse(mdMath)
        check(mathBlocks.count == 3, "expected 3 blocks, got \(mathBlocks.count)")
        if case .mathBlock(let tex1) = mathBlocks[1] {
            check(tex1.contains("\\frac{\\pi^2}{6}"), "missing frac in mathBlock 1")
            let ast = MathParser.parse(tex1)
            if case .row(let items) = ast {
                check(items.count >= 4, "expected parsed math row nodes")
            } else {
                check(false, "expected .row AST")
            }
        } else {
            check(false, "block 1 not mathBlock")
        }
        if case .mathBlock(let tex2) = mathBlocks[2] {
            check(tex2 == "\\sqrt[3]{x^2 + 1}", "block 2 tex mismatch: \(tex2)")
            let ast = MathParser.parse(tex2)
            if case .sqrt(let idx, _) = ast {
                check(idx != nil, "expected cube root index")
            } else {
                check(false, "expected .sqrt AST, got \(ast)")
            }
        } else {
            check(false, "block 2 not mathBlock")
        }

        // 3. Inline math splitting & currency guard
        let segs = MathTex.splitInline("Inline $E = mc^2$ and \\(x_i + \\alpha\\) costs $5 to $10 and `$not_math$`.")
        let mathSegs = segs.compactMap { seg -> String? in
            if case .math(let s) = seg { return s }
            return nil
        }
        check(mathSegs == ["E = mc^2", "x_i + \\alpha"], "unexpected inline math segments: \(mathSegs)")

        // 4. Fenced code with language, blockquote, task list, horizontal rule
        let rich = """
        ## Title

        > Quoted line 1
        > Quoted line 2

        - [x] Done item
        - [ ] Todo item

        ---

        ```swift
        let x = 1
        ```
        """
        let richBlocks = MarkdownParser.parse(rich)
        check(richBlocks.count == 6, "expected 6 blocks, got \(richBlocks.count)")
        if case .heading(2, "Title") = richBlocks[0] {} else { check(false, "heading mismatch") }
        if case .blockquote(let q) = richBlocks[1] { check(q.count == 2, "blockquote lines") } else { check(false, "blockquote mismatch") }
        if case .listItem("Done item", _, 0, true) = richBlocks[2] {} else { check(false, "checked item mismatch") }
        if case .listItem("Todo item", _, 0, false) = richBlocks[3] {} else { check(false, "unchecked item mismatch") }
        if case .rule = richBlocks[4] {} else { check(false, "rule mismatch") }
        if case .code("swift", "let x = 1") = richBlocks[5] {} else { check(false, "code block mismatch") }

        print("PASS markdown table parsing, sorting and copying, code blocks, blockquotes, task lists, and inline/display LaTeX")
    }
}
