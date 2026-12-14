import AppKit
import SwiftUI

/// Source row indices stay stable when the table is sorted or another row
/// streams in. Two rows with identical contents can still be selected separately.
@MainActor
struct MarkdownTable {
    let headers: [String]
    let alignments: [MarkdownBlock.Alignment]
    let rows: [[String]]
    let size: CGFloat
    private let widths: [CGFloat]
    private let minimums: [CGFloat]
    private let flexibleWidth: CGFloat
    private let naturalWidth: CGFloat

    init(headers: [String], alignments: [MarkdownBlock.Alignment], rows: [[String]], size: CGFloat) {
        self.headers = headers
        self.alignments = alignments
        self.rows = rows
        self.size = size
        // A horizontally scrolling table gets an unbounded width. Give each
        // column a concrete width so wrapped text contributes its full height.
        let font = NSFont.systemFont(ofSize: size, weight: .medium)
        func width(_ value: String) -> CGFloat {
            let label = String(MathTex.inlineRich(value, size: size).characters.prefix(80))
            return ceil((label as NSString).size(withAttributes: [.font: font]).width) + 17
        }
        let sortWidth: CGFloat = rows.count > 1 ? 22 : 0
        let minimums = headers.map { min(116, max(64, width($0) + sortWidth)) }
        self.minimums = minimums
        widths = headers.indices.map { column in
            var best = minimums[column]
            for row in rows {
                if best >= 240 { break }
                best = max(best, width(row[column]))
            }
            return min(best, 240)
        }
        let checkboxWidth: CGFloat = rows.isEmpty ? 0 : 24
        naturalWidth = widths.reduce(checkboxWidth, +)
        flexibleWidth = naturalWidth - minimums.reduce(checkboxWidth, +)
    }

    func width(_ column: Int, in available: CGFloat) -> CGFloat {
        if available >= naturalWidth {
            return widths[column] + (available - naturalWidth) / CGFloat(widths.count)
        }
        // Wrap long values before requiring horizontal scrolling. Reserve
        // space for the sort buttons even when the sidebar is narrow.
        guard flexibleWidth > 0 else { return minimums[column] }
        let shrink = min(1, (naturalWidth - available) / flexibleWidth)
        return widths[column] - shrink * (widths[column] - minimums[column])
    }

    struct Order {
        private(set) var column: Int?
        private(set) var ascending = true

        mutating func cycle(column: Int) {
            if self.column != column {
                self.column = column
                ascending = true
            } else if ascending {
                ascending = false
            } else {
                self = Order()
            }
        }
    }

    func rich(_ cell: String) -> AttributedString {
        MathTex.inlineRich(cell, size: size)
    }

    private func plain(_ cell: String) -> String {
        String(rich(cell).characters)
    }

    private struct SortKey {
        let text: String
        let number: Decimal?
        let missing: Bool

        init(_ value: String) {
            text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            missing = ["", "-", "–", "—", "n/a", "na", "unknown", "not listed", "not available"].contains(text.lowercased())
            // Prices, percentages and measurements often have a unit after
            // the value. Don't pull digits out of product names or dates.
            let amount = #/^([+−-]?)\s*\p{Sc}?\s*([+−-]?)((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?|\.[0-9]+)(?=\s|%|\/|$)/#
            if let match = text.firstMatch(of: amount),
               let value = Decimal(string: match.3.replacingOccurrences(of: ",", with: "")) {
                number = [match.1, match.2].contains { $0 == "-" || $0 == "−" } ? -value : value
            } else {
                number = nil
            }
        }
    }

    func rowIDs(by order: Order) -> [Int] {
        guard let column = order.column, headers.indices.contains(column) else { return Array(rows.indices) }
        // Parse each cell once, outside the sort. Keep ties in source order
        // and unavailable values at the bottom in both directions.
        let keys = rows.map { SortKey(plain($0[column])) }
        return rows.indices.sorted {
            let lhs = keys[$0], rhs = keys[$1]
            if lhs.missing { return false }
            if rhs.missing { return true }
            switch (lhs.number, rhs.number) {
            case let (a?, b?): return order.ascending ? a < b : a > b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                return lhs.text.localizedStandardCompare(rhs.text) == (order.ascending ? .orderedAscending : .orderedDescending)
            }
        }
    }

    enum Format { case tsv, markdown }

    func export(_ format: Format, order: Order, selected: Set<Int>) -> String {
        let ids = rowIDs(by: order).filter { selected.isEmpty || selected.contains($0) }
        switch format {
        case .tsv:
            let breaks = CharacterSet.newlines.union(.init(charactersIn: "\t"))
            func cell(_ source: String) -> String {
                let value = plain(source).components(separatedBy: breaks).joined(separator: " ")
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
                // Agent replies may quote arbitrary page text. Keep spreadsheet
                // formulas literal while allowing signed figures to stay numeric.
                guard let first = trimmed.first, "=+-@".contains(first),
                      trimmed.wholeMatch(of: #/[+-](?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)%?/#) == nil else { return value }
                return "'" + value
            }
            return ([headers] + ids.map { rows[$0] }).map { row in
                row.map(cell).joined(separator: "\t")
            }.joined(separator: "\n")
        case .markdown:
            func line(_ cells: [String]) -> String {
                let content = cells.map { $0.replacingOccurrences(of: "|", with: "\\|") }
                return "| " + content.joined(separator: " | ") + " |"
            }
            let separator = alignments.map { alignment in
                switch alignment {
                case .leading: return "---"
                case .center: return ":---:"
                case .trailing: return "---:"
                }
            }
            return ([line(headers), line(separator)] + ids.map { line(rows[$0]) }).joined(separator: "\n")
        }
    }
}

struct MarkdownTableCard: View {
    let table: MarkdownTable
    @State private var order = MarkdownTable.Order()
    @State private var selected: Set<Int> = []
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        if !table.rows.isEmpty {
                            Toggle("Select all rows", sources: table.rows.indices.map(selection), isOn: \.self)
                                .labelsHidden()
                                .help("Select all rows")
                                .padding(.leading, 10)
                                .padding(.vertical, 8)
                        }
                        ForEach(table.headers.indices, id: \.self) { column in
                            cell(column) { header(column) }
                        }
                    }
                    .background(Palette.wash.opacity(0.85))

                    ForEach(Array(table.rowIDs(by: order).enumerated()), id: \.element) { position, row in
                        Divider()
                        HStack(alignment: .top, spacing: 0) {
                            Toggle("Select row \(position + 1)", isOn: selection(row))
                                .labelsHidden()
                                .padding(.leading, 10)
                                .padding(.vertical, 8)
                            ForEach(table.headers.indices, id: \.self) { column in
                                cell(column) {
                                    Text(table.rich(table.rows[row][column]))
                                        .foregroundStyle(Palette.ink.opacity(0.92))
                                        .lineSpacing(2.5)
                                }
                            }
                        }
                        .background(selected.contains(row) ? Palette.accent.opacity(0.1) :
                                    (position.isMultiple(of: 2) ? Color.clear : Palette.ink.opacity(0.025)))
                    }
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.system(size: table.size))
            }
            if !table.rows.isEmpty {
                Divider()
                footer
            }
        }
        .background(Palette.ground.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 0.75))
    }

    private func selection(_ row: Int) -> Binding<Bool> {
        Binding(get: { selected.contains(row) }, set: { on in
            if on { selected.insert(row) } else { selected.remove(row) }
        })
    }

    private func header(_ column: Int) -> some View {
        let title = table.rich(table.headers[column])
        let name = title.characters.isEmpty ? "column \(column + 1)" : String(title.characters)
        let active = order.column == column
        let direction = order.ascending ? "ascending" : "descending"
        let next = !active ? "Sort ascending" : order.ascending ? "Sort descending" : "Restore original order"
        let sortable = table.rows.count > 1
        let linked = title.runs.contains { $0.link != nil }
        return HStack(spacing: 4) {
            // Linked headings need to keep the reply's openURL handler.
            if linked || !sortable { Text(title) }
            if sortable {
                Button { order.cycle(column: column) } label: {
                    HStack(spacing: 4) {
                        if !linked { Text(title) }
                        Image(systemName: active ? (order.ascending ? "chevron.up" : "chevron.down") : "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(active ? Palette.accent : Palette.muted)
                            .frame(width: 18, height: 18)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .textSelection(.disabled)
                .accessibilityLabel("Sort by \(name)")
                .accessibilityValue(active ? direction : "Unsorted")
                .accessibilityHint(next)
                .help(next)
            }
        }
        .font(.system(size: table.size, weight: .semibold))
    }

    private func cell<Content: View>(_ column: Int, @ViewBuilder content: () -> Content) -> some View {
        let alignment = table.alignments[column]
        let anchor = Alignment(horizontal: alignment.horizontal, vertical: .top)
        return content()
            .multilineTextAlignment(alignment.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7)
            .padding(.vertical, 7)
            .containerRelativeFrame(.horizontal, alignment: anchor) { available, _ in
                table.width(column, in: available)
            }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if selected.isEmpty {
                Text(table.rows.count == 1 ? "1 row" : "\(table.rows.count) rows")
            } else {
                Text("\(selected.count) selected")
                Button("Clear") { selected.removeAll() }
                    .buttonStyle(.link)
                    .foregroundStyle(Palette.accent)
                    .accessibilityLabel("Clear selection")
            }
            Spacer(minLength: 0)
            Menu {
                Button("Copy as TSV") { copy(.tsv) }
                Button("Copy as Markdown") { copy(.markdown) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    Text(copied ? "Copied" : "Copy")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(copied ? Palette.safe : Palette.ink)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(selected.isEmpty ? "Copy table" : "Copy selected rows")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.muted)
        .textSelection(.disabled)
        .padding(.horizontal, 10)
        .background(Palette.wash.opacity(0.45))
    }

    private func copy(_ format: MarkdownTable.Format) {
        let text = table.export(format, order: order, selected: selected)
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(text, forType: .string)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
    }
}
