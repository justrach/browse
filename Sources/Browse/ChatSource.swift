import SwiftUI

/// Keep the same transcript and editor alive across both layouts. A narrow
/// window gives the article the whole stage until the reader goes back.
struct ChatWithSource<Chat: View>: View {
    @ObservedObject var browser: Browser
    @ViewBuilder let chat: () -> Chat

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let beside = width >= 920
            let reading = browser.chatSource != nil
            let covered = reading && !beside
            let chatWidth = reading && beside ? min(680, max(440, width * 0.45)) : width
            ZStack(alignment: .trailing) {
                chat()
                    .frame(width: chatWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(!covered)
                    .accessibilityHidden(covered)
                if let page = browser.chatSource {
                    ChatSourcePane(browser: browser, page: page)
                        .frame(width: beside ? width - chatWidth : width)
                        .background(Palette.ground)
                        .overlay(alignment: .leading) {
                            if beside { Palette.hairline.frame(width: 1) }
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
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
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
                Spacer(minLength: 0)
                if let url = page.address {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        copied = true
                    } label: {
                        HStack(spacing: 6) {
                            if page.loading {
                                Ring(size: 11)
                            } else {
                                Image(systemName: copied ? "checkmark" : "globe")
                            }
                            Text(verbatim: SiteCard.site(url))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.muted)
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
                Spacer(minLength: 0)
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
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(height: 44)
            Palette.hairline.frame(height: 1)
            Page(tab: page)
        }
    }
}
