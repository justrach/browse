import SwiftUI

/// A completed tool can be the only place a revision is mentioned. Keep
/// its title and open action in the conversation when the work folds up.
struct ChatArtifactButton: View {
    let artifact: ChatArtifact
    @Environment(\.openURL) private var openURL
    @State private var title = "HTML preview"
    @State private var hovering = false

    var body: some View {
        Button {
            openURL(artifact.url)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 18))
                    .foregroundStyle(Palette.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text("Open preview")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .frame(maxWidth: 390)
            .background(hovering ? Palette.wash : Palette.ink.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePress())
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .accessibilityLabel("Open preview of \(title)")
        .task(id: artifact.id) {
            let name = await Task.detached(priority: .utility) {
                artifact.readHTML().flatMap(FrontendDocument.title(in:))
            }.value
            if !Task.isCancelled, let name { title = name }
        }
    }
}

/// All generated pages ask in native controls before visiting a site.
/// Keep the document mounted so Cancel preserves filters and form state.
struct PreviewToolbar<Content: View>: View {
    @Binding var link: URL?
    let visit: (URL) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let url = link {
            HStack(spacing: 8) {
                Image(systemName: "globe").foregroundStyle(Palette.muted)
                Text(verbatim: url.absoluteString)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(url.absoluteString)
                Spacer(minLength: 0)
                Button("Cancel") { link = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Open link") {
                    link = nil
                    visit(url)
                }
                .buttonStyle(.borderedProminent)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 12)
        } else {
            content()
        }
    }
}

/// Links to older revisions and sidebar previews get a separate window
/// surface, sized from the host window rather than the default form width.
struct ChatArtifactPreview: View {
    let artifact: ChatArtifact
    let visit: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let room = Links.window?.contentLayoutRect.size ?? CGSize(width: 1024, height: 800)
        SavedVisual(artifact: artifact, expanded: true, toggle: { dismiss() }) { url in
            dismiss()
            visit(url)
        }
        .frame(width: min(1024, max(300, room.width - 80)),
               height: min(820, max(300, room.height - 110)))
    }
}

/// Keep a single WebKit instance as the reader switches between the reply
/// and a larger view. Only a change of saved document replaces the page.
struct SavedVisual: View {
    let artifact: ChatArtifact
    let expanded: Bool
    var compact = false
    let toggle: () -> Void
    let visit: (URL) -> Void
    @State private var html: String?
    @State private var title = "HTML preview"
    @State private var unavailable = false
    @State private var link: URL?

    var body: some View {
        let inset: CGFloat = expanded ? (compact ? 10 : 20) : 0
        VStack(spacing: 0) {
            if expanded || link != nil {
                PreviewToolbar(link: $link, visit: visit) {
                    HStack(spacing: 8) {
                        Text(verbatim: title)
                            .lineLimit(1)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Palette.muted)
                        Spacer()
                        Button(action: toggle) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Palette.muted)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(TactilePress())
                        .help("Close expanded preview")
                        .accessibilityLabel("Close expanded preview")
                        .keyboardShortcut(.cancelAction)
                    }
                    .padding(.leading, inset)
                    .padding(.trailing, 9)
                }
                .frame(height: expanded ? Metrics.chatHeader : 36)
            }
            document
                .padding(.horizontal, inset)
                .padding(.bottom, inset)
        }
        .background(Palette.ground)
        .overlay(alignment: .topTrailing) {
            if !expanded, link == nil, html != nil {
                Button(action: toggle) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 26, height: 26)
                        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.hairline))
                        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactilePress())
                .padding(7)
                .help("Expand preview")
                .accessibilityLabel("Expand preview of \(title)")
            }
        }
        .task(id: artifact.id) {
            let result = await Task.detached(priority: .userInitiated) {
                let page = artifact.readHTML()
                return (page, page.flatMap(FrontendDocument.title(in:)))
            }.value
            guard !Task.isCancelled else { return }
            html = result.0
            title = result.1 ?? "HTML preview"
            unavailable = result.0 == nil
        }
    }

    @ViewBuilder private var document: some View {
        if let html {
            FrontendWebView(html: html, picking: false, selected: nil, offerLink: { link = $0 }) { _, _ in }
        } else if unavailable {
            VStack(spacing: 8) {
                Image(systemName: "doc.questionmark").font(.title)
                Text("Preview unavailable").font(.headline)
                Text("Browse couldn’t read this saved page. Ask graff to recreate it in this chat.")
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 310)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
