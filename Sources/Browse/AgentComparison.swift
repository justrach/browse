import SwiftUI
import WebKit

/// Pick pages without reading them. Only an explicit Send reads a page.
struct AgentComparison: View {
    private(set) static weak var host: NSWindow?
    @ObservedObject var browser: Browser
    @ObservedObject var agent: Agent
    let full: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<UUID> = []
    @State private var pages: [Page] = []
    @State private var focus = ""
    @State private var error: String?
    @State private var initialDraft = ""

    private struct Page: Identifiable {
        let id: UUID
        let title: String
        let document: ComparisonPages.Document
        var url: URL { document.url }
        let required: Bool
        let tab: Tab
    }

    private func snapshot() -> [Page] {
        browser.tabs.compactMap { tab in
            guard let document = ComparisonPages.Document(tab) else { return nil }
            return Page(id: tab.id, title: tab.label, document: document, required: tab === agent.pinned, tab: tab)
        }
    }

    private func reload() {
        pages = snapshot()
        let available = Set(pages.map(\.id))
        let attached = Set(agent.mentionedTabs.map(\.id))
        chosen = attached.intersection(available)
        if let pinned = agent.pinned {
            chosen.insert(pinned.id)
        } else if agent.comparison == nil, agent.withPage, !full, let id = browser.active?.id, available.contains(id) {
            chosen.insert(id)
        }
        if !chosen.isSubset(of: available) {
            error = "Unpin the unavailable page before comparing."
        } else if !attached.isSubset(of: available) || agent.comparison?.matches(agent.mentionedTabs) == false {
            error = "Some pages changed. Review the selection again."
        }
    }

    private func prepare() {
        let selected = pages.filter { chosen.contains($0.id) }
        let selection = ComparisonPages(browser: browser, documents: Dictionary(
            uniqueKeysWithValues: selected.map { ($0.id, $0.document) }
        ))
        guard agent.draft == initialDraft, !agent.waitingForTab, agent.asking == nil,
              agent.composer.editingQueueID == nil, selected.count == chosen.count,
              agent.prepareComparison(selection, tabs: selected.map(\.tab), focus: focus) else {
            reload()
            error = "The tabs or draft changed. Review the selection again."
            return
        }
        dismiss()
        browser.focusAgent()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Compare tabs").font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(chosen.count) selected").monospacedDigit().foregroundStyle(Palette.muted)
            }
            Text("Choose two or more pages. Review the draft before sending it to graff.")
                .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Divider()
            if pages.isEmpty {
                Text("Open two web pages in this space to compare them.")
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(pages) { item in
                            Toggle(isOn: Binding(get: { chosen.contains(item.id) }, set: { on in
                                if on { chosen.insert(item.id) } else { chosen.remove(item.id) }
                            })) {
                                HStack(spacing: 9) {
                                    Mark(icon: item.tab.icon, letter: item.tab.monogram, size: 16)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                        Text(verbatim: item.url.host() ?? "").font(.system(size: 11))
                                            .foregroundStyle(Palette.muted).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if item.required {
                                        Text("Pinned").font(.caption).foregroundStyle(Palette.muted)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .toggleStyle(.checkbox)
                            .disabled(item.required)
                            .padding(.horizontal, 9).padding(.vertical, 7)
                            .background(chosen.contains(item.id) ? Palette.wash : .clear, in: RoundedRectangle(cornerRadius: 9))
                            .help(item.url.absoluteString)
                        }
                    }
                }
            }
            Divider()
            TextField("What matters?  Price, features, trade-offs…", text: $focus)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Comparison criteria, optional")
            HStack {
                Text(error ?? "Only loaded, non-private pages are listed.")
                    .font(.callout).foregroundStyle(error == nil ? Palette.muted : Palette.unsafe)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Prepare Draft", action: prepare)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.count < 2 || !chosen.isSubset(of: Set(pages.map(\.id))) || agent.waitingForTab)
            }
        }
        .padding(20)
        .frame(width: 520, height: 380)
        .background(Palette.ground)
        .background(WindowSetup { Self.host = $0 })
        .onAppear {
            initialDraft = agent.draft
            if let criteria = ComparisonPages.criteria(in: initialDraft) { focus = criteria }
            else if !"/compare".hasPrefix(initialDraft.lowercased()) { focus = initialDraft }
            reload()
        }
        .onDisappear { Self.host = nil }
    }
}
