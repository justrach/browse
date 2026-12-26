import SwiftUI

struct ChatPaneBorder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Split.corner, style: .continuous)
            .strokeBorder(Palette.hairline, lineWidth: 0.75)
            .allowsHitTesting(false)
    }
}

/// Keep the same transcript and editor alive across both layouts. A narrow
/// window gives the article the whole stage until the reader goes back.
struct ChatWithSource<Chat: View>: View {
    @ObservedObject var browser: Browser
    let framed: Bool
    @ViewBuilder let chat: () -> Chat

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let beside = width >= 920
            let reading = browser.chatSource != nil
            let covered = reading && !beside
            let gap = framed && beside ? Split.gap : 0
            let splitWidth = min(680, max(440, ((width - gap) * 0.45).rounded()))
            let chatWidth = reading && beside ? splitWidth : width
            ZStack(alignment: .trailing) {
                chat()
                    .frame(width: chatWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(covered ? 0 : 1)
                    .allowsHitTesting(!covered)
                    .disabled(covered)
                    .accessibilityHidden(covered)
                if let page = browser.chatSource {
                    ChatSourcePane(browser: browser, page: page, framed: framed)
                        .frame(width: beside ? width - chatWidth - gap : width)
                        .overlay(alignment: .leading) {
                            if framed {
                                ChatPaneBorder()
                            } else if beside {
                                Palette.hairline.frame(width: 1)
                            }
                        }
                        // Hit testing alone leaves a hidden editor accepting
                        // keystrokes when the pane covers it on resize.
                        .task(id: covered) {
                            guard covered else { return }
                            await Task.yield()
                            guard !Task.isCancelled, browser.chatSource === page,
                                  let web = page.built, let window = web.window else { return }
                            window.makeFirstResponder(web)
                        }
                        .transition(Motion.reduced ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .clipped()
            .animation(Motion.reduced ? nil : Motion.panelSlide, value: reading)
        }
    }
}

private struct ChatSourcePane: View {
    let browser: Browser
    @ObservedObject var page: Tab
    let framed: Bool
    @State private var copied = false

    var body: some View {
        let corner = framed ? Split.corner : 0
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                navigation.frame(maxWidth: .infinity, alignment: .leading)
                site
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, Metrics.chatHeaderInset)
            .frame(height: Metrics.chatHeader)
            .overlay(alignment: .bottom) { Palette.hairline.frame(height: 1) }
            Page(tab: page, corners: .init(radius: corner, belowToolbar: true))
        }
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    private var navigation: some View {
        HStack(spacing: 6) {
            Button(action: browser.returnToChat) {
                Label("Back to chat", systemImage: "chevron.left")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(Palette.wash, in: Capsule())
            }
            .buttonStyle(TactilePress())
            .fixedSize()
            .help("Back to chat   Esc")

            if page.canGoBack || page.canGoForward {
                Door(icon: "chevron.left", help: "Previous page") { page.back() }
                    .disabled(!page.canGoBack)
                    .opacity(page.canGoBack ? 1 : 0.4)
                Door(icon: "chevron.right", help: "Next page") { page.forward() }
                    .disabled(!page.canGoForward)
                    .opacity(page.canGoForward ? 1 : 0.4)
            }
        }
    }

    @ViewBuilder
    private var site: some View {
        if let url = page.address {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                copied = true
            } label: {
                HStack(spacing: 6) {
                    Group {
                        if page.loading {
                            Ring(size: 11)
                        } else {
                            Image(systemName: copied ? "checkmark" : "globe")
                        }
                    }
                    .frame(width: 14)
                    Text(verbatim: SiteCard.site(url))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.muted)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Copy link\n\(url.absoluteString)")
            .accessibilityLabel("Copy link to \(SiteCard.site(url))")
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                copied = false
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 6) {
            Door(icon: page.loading ? "xmark" : "arrow.clockwise", help: page.loading ? "Stop" : "Reload") {
                if page.loading { page.stop() } else { page.reload() }
            }
            Button(action: browser.keepPeek) {
                ViewThatFits(in: .horizontal) {
                    Label("Keep in tabs", systemImage: "plus.square.on.square").fixedSize()
                    Image(systemName: "plus.square.on.square").frame(width: 28)
                }
                .font(.system(size: 12, weight: .medium))
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(TactilePress())
            .help("Keep in a new tab without leaving the chat")
            .accessibilityLabel("Keep in a new tab")
        }
    }
}
