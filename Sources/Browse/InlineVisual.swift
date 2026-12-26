import SwiftUI

/// The transcript reserves the space. Its offsets also let the same WebKit
/// view expand above the conversation without reloading or losing form state.
struct VisualBounds: PreferenceKey {
    var card: Anchor<CGRect>?
    var viewport: Anchor<CGRect>?
    static let defaultValue = VisualBounds()

    static func reduce(value: inout VisualBounds, nextValue: () -> VisualBounds) {
        let next = nextValue()
        value.card = next.card ?? value.card
        value.viewport = next.viewport ?? value.viewport
    }
}

struct VisualSlot: View {
    var building: Bool
    var saved = false

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Palette.ink.opacity(0.035))
            .overlay(alignment: .bottomLeading) {
                if building {
                    HStack(spacing: 8) {
                        PulseDot(color: Palette.muted, size: 6, active: !Motion.reduced)
                        Text("Building visual").font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Palette.muted)
                    .padding(16)
                }
            }
            .anchorPreference(key: VisualBounds.self, value: .bounds) {
                building ? VisualBounds() : VisualBounds(card: $0)
            }
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical) { height, _ in
                saved ? min(560, max(260, height - 80)) : min(535, max(270, height - 146))
            }
            .transition(Motion.reduced ? .opacity : .opacity.combined(with: .offset(y: 7)))
    }
}

struct InlineVisual: ViewModifier {
    let browser: Browser
    let session: FrontendSession?
    let artifact: ChatArtifact?
    @Binding var expanded: Bool

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!expanded)
            .disabled(expanded)
            .accessibilityHidden(expanded)
            .overlayPreferenceValue(VisualBounds.self) { bounds in
                if artifact != nil || session?.html != nil, let card = bounds.card, let viewport = bounds.viewport {
                    GeometryReader { box in
                        let room = CGRect(origin: .zero, size: box.size)
                        let rect = expanded ? expandedRect(in: room) : box[card]
                        let visible = expanded ? room : box[viewport]
                        ZStack {
                            if expanded {
                                Rectangle()
                                    .fill(.thinMaterial)
                                    .overlay(Color.black.opacity(0.10))
                                    .onTapGesture { toggle() }
                                    .transition(.opacity)
                            }
                            preview(width: rect.width)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX - visible.minX, y: rect.midY - visible.minY)
                            .frame(width: visible.width, height: visible.height)
                            .clipped()
                            .contentShape(Rectangle().path(in: CGRect(
                                x: rect.minX - visible.minX, y: rect.minY - visible.minY,
                                width: rect.width, height: rect.height
                            )).intersection(Path(CGRect(origin: .zero, size: visible.size))))
                            .position(x: visible.midX, y: visible.midY)
                        }
                        .frame(width: box.size.width, height: box.size.height)
                    }
                    .transition(.opacity)
                    .onDisappear { expanded = false }
                }
            }
            .onChange(of: artifact) { _, _ in expanded = false }
            .animation(Motion.fade, value: session?.revision)
    }

    @ViewBuilder private func preview(width: CGFloat) -> some View {
        if let artifact {
            let shape = RoundedRectangle(cornerRadius: expanded ? 20 : 12, style: .continuous)
            SavedVisual(artifact: artifact, expanded: expanded, compact: width < Metrics.chat,
                        toggle: toggle, visit: visit)
                .id(artifact.id)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
                .shadow(color: .black.opacity(expanded ? 0.16 : 0), radius: expanded ? 22 : 0, y: 10)
        } else if let html = session?.html {
            VisualCard(html: html, expanded: expanded, toggle: toggle, visit: visit) {
                browser.agent.frontend?.inline = false
            }
            .id(session?.revision)
        }
    }

    private func visit(_ url: URL) {
        if expanded { toggle() }
        browser.openChatLink(url)
    }

    private func expandedRect(in room: CGRect) -> CGRect {
        // At compact sizes share the normal chat gutter between the
        // backdrop and the document, so expanding never narrows the page.
        let inset = min(54, room.height * 0.072, max(10, (room.width - Metrics.chat) / 2))
        let width = min(1024, room.width - 2 * inset)
        return CGRect(x: (room.width - width) / 2, y: inset, width: width, height: max(1, room.height - 2 * inset))
    }

    private func toggle() {
        withAnimation(Motion.reduced ? nil : .spring(duration: 0.34, bounce: 0.08)) {
            expanded.toggle()
        }
    }
}

private struct VisualCard: View {
    let html: String
    let expanded: Bool
    let toggle: () -> Void
    let visit: (URL) -> Void
    let edit: () -> Void
    @State private var title = "Visual"
    @State private var link: URL?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: expanded ? 20 : 16, style: .continuous)
        VStack(spacing: 0) {
            PreviewToolbar(link: $link, visit: visit) { controls }
                .frame(height: expanded ? 46 : 36)
            GeometryReader { frame in
                // Fit a desktop canvas inside the transcript. At phone sizes
                // let the document switch to its own responsive layout.
                let width = frame.size.width
                let zoom = width < 600 ? 1 : min(1, max(0.5, width / 1360))
                FrontendWebView(html: html, picking: false, selected: nil, zoom: zoom,
                                offerLink: { link = $0 }) { _, _ in }
            }
            .padding([.horizontal, .bottom], expanded ? 20 : 0)
        }
        .background(Palette.ground)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.75).allowsHitTesting(false))
        .shadow(color: .black.opacity(expanded ? 0.18 : 0.035), radius: expanded ? 24 : 6, y: expanded ? 10 : 2)
        .onAppear {
            title = FrontendDocument.title(in: html) ?? "Visual"
        }
    }

    private var controls: some View {
        HStack(spacing: 5) {
            Text(verbatim: title)
                .lineLimit(1)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Palette.muted)
            Spacer()
            if expanded {
                Door(icon: "xmark.circle.fill", help: "Close expanded visual", act: toggle)
                    .accessibilityLabel("Close expanded visual")
                    .keyboardShortcut(.cancelAction)
            } else {
                Button(action: edit) {
                    Label("Edit", systemImage: "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.muted)
                }
                .buttonStyle(TactilePress())
                .help("Edit beside the chat, try phone width or save HTML")
                .accessibilityLabel("Edit visual")
                Door(icon: "arrow.up.right.and.arrow.down.left", help: "Expand visual", act: toggle)
                    .accessibilityLabel("Expand visual")
            }
        }
        .padding(.leading, expanded ? 22 : 14)
        .padding(.trailing, expanded ? 12 : 6)
    }
}
