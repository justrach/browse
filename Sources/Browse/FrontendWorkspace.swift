import SwiftUI
import UniformTypeIdentifiers

extension Browser {
    func toggleFrontendPicker() {
        guard talkOnStage, agent.canPickFrontendElement || agent.frontend?.picking == true else { return }
        agent.frontend?.picking.toggle()
    }

    func pickedFrontendElement(_ selector: String, width: Int, revision: UUID?) {
        guard agent.frontend?.picking == true, let revision, agent.frontend?.revision == revision else { return }
        agent.frontend?.picking = false
        guard talkOnStage, agent.canPickFrontendElement,
              let target = FrontendTarget(revision: revision, selector: selector, viewport: width) else { return }
        agent.frontend?.target = target
        focusAgent()
    }
}

struct FrontendWorkspace<Conversation: View>: View {
    let browser: Browser
    let session: FrontendSession
    let working: Bool
    let close: () -> Void
    let example: (String) -> Void
    @ViewBuilder let conversation: () -> Conversation

    private enum Display { case fit, phone, code }
    @State private var display: Display = .fit
    @State private var saveError: String?
    @State private var copied = false
    @State private var link: URL?

    var body: some View {
        GeometryReader { geo in
            let beside = geo.size.width >= 740
            let layout = beside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                preview
                Divider()
                conversation()
                    .frame(width: beside ? min(460, max(370, geo.size.width * 0.35)) : nil,
                           height: beside ? nil : geo.size.height * 0.5)
            }
        }
        .alert("Couldn’t save HTML", isPresented: Binding(get: { saveError != nil }, set: { _ in saveError = nil })) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            PreviewToolbar(link: $link, visit: browser.openChatLink) { controls }
                .onChange(of: session.revision) { _, _ in link = nil }
                .frame(height: 44)
                .foregroundStyle(Palette.ink)
            Divider()
            if session.missingDocument && !working {
                Text(session.html == nil ? "Ask graff for one complete HTML page under 512 KB."
                     : "Showing the previous version. Ask graff for one complete HTML page under 512 KB.")
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.wash)
            }
            if let html = session.html {
                ZStack {
                    FrontendWebView(html: html, picking: session.picking, selected: session.target?.selector,
                                    offerLink: { link = $0 }) { [weak browser, revision = session.revision] path, width in
                        browser?.pickedFrontendElement(path, width: width, revision: revision)
                    }
                        .id(session.revision)
                        .frame(maxWidth: display == .phone ? 390 : .infinity, maxHeight: .infinity)
                        .opacity(display == .code ? 0 : 1)
                        .allowsHitTesting(display != .code)
                        .accessibilityHidden(display == .code)
                    if display == .code {
                        ScrollView([.horizontal, .vertical]) {
                            Text(verbatim: html)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(16)
                        }
                        .background(Palette.ground)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.wash)
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if let html = session.html {
                HStack(spacing: 2) {
                    mode(.fit, "display", "Fit width")
                    mode(.phone, "iphone", "Phone width")
                    mode(.code, "chevron.left.forwardslash.chevron.right", "View HTML")
                }
                .padding(2)
                .background(Palette.wash, in: RoundedRectangle(cornerRadius: 8))
                if display != .code {
                    Button(action: browser.toggleFrontendPicker) {
                        ViewThatFits(in: .horizontal) {
                            Label(session.picking ? "Cancel" : "Select", systemImage: "cursorarrow.click")
                                .fixedSize()
                            Image(systemName: "cursorarrow.click")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .foregroundStyle(session.picking ? Palette.onAccent : Palette.ink)
                        .background(session.picking ? Palette.accent : Palette.wash, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(!browser.agent.canPickFrontendElement && !session.picking)
                    .help(session.picking ? "Cancel selection   Esc" : "Select an element to edit with graff")
                    .accessibilityLabel(session.picking ? "Cancel selection" : "Select an element to edit")
                }
                Spacer(minLength: 0)
                if working { ProgressView().controlSize(.small).help("Updating preview") }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(html, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.plain).help("Copy HTML").accessibilityLabel("Copy HTML")
                Button("Save HTML…") { save(html) }
                    .fixedSize()
            } else {
                Label("Frontend preview", systemImage: "rectangle.split.2x1")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
            }
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 22, height: 22)
            }
            .buttonStyle(.plain).help("Return to chat").accessibilityLabel("Close frontend preview")
        }
        .padding(.horizontal, 12)
    }

    private func mode(_ value: Display, _ icon: String, _ title: String) -> some View {
        Button {
            if value == .code, session.picking { browser.toggleFrontendPicker() }
            display = value
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(display == value ? Palette.ink : Palette.muted)
                .frame(width: 36, height: 24)
                .background(display == value ? Palette.ground : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(display == value ? .isSelected : [])
    }

    private var placeholder: some View {
        VStack(spacing: 14) {
            if working {
                ProgressView().controlSize(.small)
                Text("Building your page…").font(.headline)
            } else {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Palette.muted)
                Text("Build a frontend").font(.title2.weight(.semibold))
                Text("Describe a page in chat, then try it here.\nEach revision updates this preview.")
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                ViewThatFits {
                    HStack(spacing: 8) { examples }
                    VStack(spacing: 8) { examples }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.wash.opacity(0.55))
    }

    @ViewBuilder private var examples: some View {
        Button("Portfolio") {
            example("Design a typographer’s portfolio with an editorial grid, bold type specimens and a filter by project type.")
        }
        Button("Dashboard") {
            example("Build a cycling dashboard with a weekly distance chart, a date filter and a list of recent rides.")
        }
        Button("Landing page") {
            example("Make a landing page for a ceramics studio with a class schedule and an interactive workshop picker.")
        }
    }

    private func save(_ html: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "index.html"
        panel.message = "Review the code before opening it elsewhere. Preview restrictions don’t apply to the saved file."
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do { try html.write(to: url, atomically: true, encoding: .utf8) }
            catch { saveError = error.localizedDescription }
        }
    }
}

/// The composer and the expanded editor show the exact same attachment.
struct FrontendTargetBar: View {
    @ObservedObject var agent: Agent

    var body: some View {
        if let session = agent.frontend, session.picking || session.target != nil {
            HStack(spacing: 8) {
                Image(systemName: "cursorarrow.click")
                    .foregroundStyle(Palette.accent)
                if session.picking {
                    Text("Click an element in the preview")
                    Spacer(minLength: 0)
                    Button("Cancel") { agent.frontend?.picking = false }
                        .help("Cancel selection   Esc")
                } else if let target = session.target {
                    Text(verbatim: target.selector)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help("\(target.selector)\nPreview width \(target.viewport) px")
                    if let parent = target.parent {
                        Button { agent.frontend?.target = parent } label: {
                            Image(systemName: "arrow.up.to.line").frame(width: 20, height: 22)
                        }
                        .help("Select parent element\n\(parent.selector)")
                        .accessibilityLabel("Select parent element")
                    }
                    Button { agent.frontend?.target = nil } label: {
                        Image(systemName: "xmark").frame(width: 20, height: 22)
                    }
                    .help("Remove selected element")
                    .accessibilityLabel("Remove selected element")
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Palette.accent.opacity(0.09))
        }
    }
}
