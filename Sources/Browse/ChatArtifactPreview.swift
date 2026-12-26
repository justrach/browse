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

/// The same sheet works in the sidebar and in a full-page conversation.
/// Keep the preview independent of the current tab and any design in progress.
struct ChatArtifactPreview: View {
    let artifact: ChatArtifact
    let visit: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var html: String?
    @State private var unavailable = false
    @State private var link: URL?

    var body: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1024, height: 800)
        VStack(spacing: 0) {
            PreviewToolbar(link: $link, visit: { url in
                dismiss()
                visit(url)
            }) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.richtext").foregroundStyle(Palette.muted)
                    Text(verbatim: html.flatMap(FrontendDocument.title(in:)) ?? "HTML preview")
                        .lineLimit(1)
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16)
            }
            .frame(height: Metrics.chatHeader)
            .overlay(alignment: .bottom) { Palette.hairline.frame(height: 1) }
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
        .background(Palette.ground)
        .frame(minWidth: 360, idealWidth: min(980, screen.width * 0.85), maxWidth: .infinity,
               minHeight: 300, idealHeight: min(760, screen.height * 0.78), maxHeight: .infinity)
        .task(id: artifact.id) {
            let snapshot = await Task.detached(priority: .userInitiated) { artifact.readHTML() }.value
            guard !Task.isCancelled else { return }
            html = snapshot
            unavailable = snapshot == nil
        }
    }
}
