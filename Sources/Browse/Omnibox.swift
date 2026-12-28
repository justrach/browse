import SwiftUI
import AppKit

/// A single field for addresses, searches and questions, with completions below.
struct Omnibox: View {
    let browser: Browser
    /// Raised over a page by ⌘L, rather than standing on an empty tab.
    let over: Bool
    let availableWidth: CGFloat
    let stacked: Bool

    /// The field's own height — the 22 of text and 14 of air above and below it
    /// that `OmniboxFieldHost` lays out — so the list can sit below it without
    /// being stacked with it.
    static let fieldHeight: CGFloat = 22 + 14 * 2

    var body: some View {
        if browser.newTabHomeShowing {
            NewTabHome(browser: browser, chats: browser.chats, over: over)
                .id(browser.activeID)
        } else {
            classic
        }
    }

    private var classic: some View {
        ZStack {
            if over {
                // The page is still there, just out of the way.
                RoundedRectangle(cornerRadius: browser.prefs.sidebar || browser.shownSplit != nil ? Split.corner : 0,
                                 style: .continuous)
                    .fill(Palette.ground.opacity(0.74))
                    .onTapGesture { browser.dismiss() }
                    .transition(.opacity)
            }

            OmniboxFieldHost(browser: browser, omnibox: browser.omnibox, width: availableWidth - 48)
                // Narrower over one half of a split than the page is wide.
                .frame(maxWidth: Metrics.fieldWidth)
                // The list hangs below the field rather than stacking with it,
                // so a list that grows never lifts the field out from under
                // what is being typed.
                .overlay(alignment: .top) {
                    OmniboxList(browser: browser, omnibox: browser.omnibox)
                        .frame(maxWidth: Metrics.fieldWidth)
                        .offset(y: Self.fieldHeight + 8)
                }
                .padding(.horizontal, 24)
                // Lifted a little above centre: dead centre reads as low,
                // because the strip at the top isn't part of what the eye is
                // measuring.
                .padding(.bottom, stacked ? 0 : 60)
        }
    }
}

private struct OmniboxFieldHost: View {
    let browser: Browser
    let omnibox: OmniboxState
    let width: CGFloat

    @State private var shake: CGFloat = 0
    @State private var refused = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: browser.openingNewTab ? "plus.square" : "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Palette.ink.opacity(0.65))
                .frame(width: 20, height: 22)
                .accessibilityHidden(true)
                .onTapGesture { browser.askFocus() }
            AddressField(
                browser: browser,
                completed: browser.completed,
                typedCount: omnibox.typed.utf16.count,
                focusRequest: omnibox.focusRequest,
                openingNewTab: browser.openingNewTab,
                compact: width < 300
            )
            .frame(maxWidth: .infinity)
            if width >= 420, browser.prefs.usesAgent, !browser.consulting, omnibox.typed.isEmpty {
                Button { browser.ask("") } label: {
                    HStack(spacing: 6) {
                        Text("Ask graff").font(.system(size: 12, weight: .medium))
                        ShortcutBadge(keys: "⌘↩")
                    }
                    .foregroundStyle(Palette.ink.opacity(0.68))
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open graff")
                .help("Open graff, or type a question and press ⌘↩")
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Palette.ground)
                .shadow(color: .black.opacity(0.08), radius: 14, y: 5)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    refused ? Color.red.opacity(0.35) : Palette.hairline,
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
        .modifier(Shake(travel: shake))
        .animation(Motion.settle, value: refused)
        .onChange(of: omnibox.refusals) { _, _ in
            shake = 0
            refused = true
            withAnimation(.easeOut(duration: 0.5)) { shake = 1 }
        }
        .onChange(of: omnibox.typed) { _, _ in
            if refused {
                withAnimation(Motion.quick) { refused = false }
            }
        }
    }
}

/// What it thinks you mean. Places you have been come with their titles;
/// the handful of well-known addresses it starts life knowing come without
/// the weight of one.
///
/// It lives below the field, in an overlay, so arriving or leaving never
/// moves the field — and the transition that carried it in and out before
/// is kept, only anchored to its own top edge.
struct OmniboxList: View {
    let browser: Browser
    let omnibox: OmniboxState
    var availableHeight: CGFloat? = nil

    private var rows: some View {
        let _ = omnibox.faviconTick
        return VStack(spacing: 0) {
            ForEach(Array(omnibox.offers.enumerated()), id: \.element.id) { index, offer in
                OmniboxRow(offer: offer, typed: omnibox.typed, picked: omnibox.picked == index)
                    .contentShape(Rectangle())
                    .onTapGesture { browser.take(offer) }
                    .id(index)
                    .transition(.opacity)
            }
        }
    }

    var body: some View {
        Group {
            if !omnibox.offers.isEmpty {
                Group {
                    if let availableHeight {
                        ScrollViewReader { proxy in
                            ScrollView { rows }
                                .scrollBounceBehavior(.basedOnSize)
                                .onChange(of: omnibox.picked) { _, index in proxy.scrollTo(index ?? 0) }
                        }
                        .frame(height: min(availableHeight, CGFloat(omnibox.offers.count) * OmniboxRow.height))
                    } else {
                        rows
                    }
                }
                .padding(6)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Palette.ground)
                        .shadow(color: .black.opacity(0.07), radius: 20, y: 6)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Palette.hairline, lineWidth: 1)
                )
                .transition(.scale(scale: 0.98, anchor: .top).combined(with: .opacity))
            }
        }
        .animation(Motion.quick, value: omnibox.offers.isEmpty)
    }
}

private struct OmniboxRow: View {
        static let height: CGFloat = 35
        let offer: Suggestion
        /// What's in the field, for what a suggestion adds to it.
        let typed: String
        /// Where the arrow keys have walked to. The pointer gets its own,
        /// quieter mark, and changes nothing but the look of the row.
        let picked: Bool

        private var weight: Font.Weight {
            switch offer.kind {
            case .search, .google, .searched, .ask: return .semibold
            default: return .regular
            }
        }

        /// Keep the typed prefix at full contrast and emphasize the completion.
        private var words: Text {
            let start = typed.trimmingCharacters(in: .whitespaces)
            let key = offer.key
            guard offer.kind == .google || offer.kind == .searched,
                  !start.isEmpty, key.count > start.count,
                  key.lowercased().hasPrefix(start.lowercased())
            else { return Text(key) }
            let split = key.index(key.startIndex, offsetBy: start.count)
            return Text(key[..<split]) + Text(key[split...]).fontWeight(.bold)
        }

        @State private var hovering = false

        var body: some View {
            HStack(spacing: 10) {
                switch offer.kind {
                case .search, .google:
                    // The engine's own icon, on its suggestions too: a search
                    // sent to a site says so with the site rather than a
                    // magnifying glass. Browser.guess fetches it once when no
                    // page of it has been open; the glass is what the row
                    // wears until it's here.
                    if let host = offer.url.host()?.lowercased(), let icon = Favicons.shared.cached(host) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 14, height: 14)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    } else {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.muted)
                    }
                case .searched:
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.muted)
                case .ask:
                    GraffMark(size: 13, color: Palette.muted)
                case .open:
                    // Already open: naming it takes you back to it rather than
                    // opening a second copy.
                    Circle()
                        .fill(Palette.ink.opacity(0.55))
                        .frame(width: 5, height: 5)
                        .padding(.horizontal, 2)
                case .bookmark:
                    if let host = offer.url.host()?.lowercased(), let icon = Favicons.shared.cached(host) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 14, height: 14)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    } else {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.muted)
                    }
                case .visited, .known:
                    if let host = offer.url.host()?.lowercased(), let icon = Favicons.shared.cached(host) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 14, height: 14)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(Palette.muted.opacity(0.75))
                    }
                case .elsewhere:
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.muted)
                }
                words
                    .font(.system(size: 14, weight: weight))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)

                if !offer.title.isEmpty {
                    Text(offer.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.ink.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if offer.kind == .bookmark {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Palette.muted.opacity(0.65))
                }
                if offer.tab != nil && offer.kind != .open {
                    Text("Open tab")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.ink.opacity(0.72))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Palette.ink.opacity(0.06)))
                }
                if offer.kind == .ask {
                    Text("⌘↩")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(Palette.ink.opacity(0.72))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.height)
            .background {
                if picked {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Palette.wash)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Palette.hover)
                }
            }
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
        }
}

/// NSTextField subclass that notifies its coordinator the instant AppKit
/// attaches it to a window, eliminating the SwiftUI mount race where ⌘L
/// requested focus before `field.window` existed.
private final class FocusableAddressField: NSTextField {
    var onMoveToWindow: ((NSTextField) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onMoveToWindow?(self)
        }
    }
}

/// The field itself, in AppKit.
///
/// SwiftUI's TextField can hold a string and nothing else, and the whole point
/// here is the part you didn't type: the rest of the address, already there and
/// selected, so carrying on typing replaces it and Return accepts it. That
/// needs a real text field and its delegate.
struct AddressField: NSViewRepresentable {
    let browser: Browser
    let completed: String
    /// NSTextView selection ranges count UTF-16 code units.
    let typedCount: Int
    let focusRequest: Int
    let openingNewTab: Bool
    let compact: Bool
    var switchToAsk: (() -> Void)? = nil

    private var prompt: String {
        if switchToAsk != nil { return compact ? "Search or enter URL" : "Search or type a URL" }
        if compact { return openingNewTab ? "Open in new tab" : "Search or enter URL" }
        return openingNewTab ? "Search or open in a new tab" : "Search or enter an address"
    }

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser) }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusableAddressField()
        field.delegate = context.coordinator
        field.onMoveToWindow = { [weak coordinator = context.coordinator] attached in
            coordinator?.fulfillPendingFocus(in: attached)
        }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15.5)
        field.textColor = Palette.NS.ink
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        // SwiftUI picks its own colour for a placeholder, and on a pale ground
        // that colour was near-white.
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        updatePrompt(field, context: context)
        return field
    }

    private func updatePrompt(_ field: NSTextField, context: Context) {
        guard context.coordinator.lastPrompt != prompt else { return }
        context.coordinator.lastPrompt = prompt
        field.setAccessibilityLabel(prompt)
        field.placeholderAttributedString = NSAttributedString(
            string: prompt,
            attributes: [
                .font: NSFont.systemFont(ofSize: 15.5),
                .foregroundColor: Palette.NS.ink.withAlphaComponent(0.65),
            ]
        )
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.browser = browser
        coordinator.switchToAsk = switchToAsk
        updatePrompt(field, context: context)

        let needsFocus = coordinator.answered != focusRequest
        if needsFocus {
            coordinator.pendingFocusRequest = focusRequest
        }

        // Only when something other than typing changed it — ⌘L arriving with
        // an address, a walk through the list, a submit clearing it.
        //
        // Comparing against the field's own text instead would undo every
        // backspace: deleting leaves the field shorter than what the browser
        // still considers complete, and the next update would helpfully type
        // it back in. That is a field you cannot shorten, and it reads exactly
        // like one that has stopped responding.
        if completed != coordinator.synced {
            coordinator.synced = completed
            field.stringValue = completed
            if !needsFocus && coordinator.pendingFocusRequest == nil {
                coordinator.select(from: typedCount, in: field)
            }
        }

        if needsFocus {
            coordinator.fulfillPendingFocus(in: field)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var browser: Browser
        var switchToAsk: (() -> Void)?
        var answered = -1
        var pendingFocusRequest: Int?
        /// The last value pushed in from the browser side, so an update can
        /// tell a change worth applying from one it made itself.
        var synced = ""
        var lastPrompt: String?

        /// A backspace has to be allowed to actually take a letter off. Without
        /// this the field puts the same letter straight back as a completion
        /// and the address can never be shortened.
        private var deleting = false

        init(browser: Browser) {
            self.browser = browser
        }

        /// Focuses the address field and selects all text, retrying briefly if
        /// SwiftUI is still attaching the view to its window so ⌘L never drops
        /// focus or leaves the URL unselected.
        @MainActor
        func fulfillPendingFocus(in field: NSTextField, retries: Int = 8) {
            guard let targetRequest = pendingFocusRequest else { return }
            guard let window = field.window else { return }
            let selectNow: @MainActor () -> Void = { [weak self, weak field, weak window] in
                guard let self, let field, let window else { return }
                // The outgoing field can still be attached during the sidebar
                // animation. Only the field that will remain may take focus.
                guard self.pendingFocusRequest == targetRequest, field.window === window,
                      self.browser.fieldShowing, !self.browser.talkOnStage,
                      (self.switchToAsk != nil) == self.browser.newTabHomeShowing else { return }
                let want = self.browser.completed
                if field.stringValue != want {
                    field.stringValue = want
                    self.synced = want
                }
                if window.firstResponder !== field.currentEditor() {
                    window.makeFirstResponder(field)
                }
                guard let editor = field.currentEditor() as? NSTextView else {
                    if retries > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                            MainActor.assumeIsolated {
                                self.fulfillPendingFocus(in: field, retries: retries - 1)
                            }
                        }
                    }
                    return
                }
                editor.isContinuousSpellCheckingEnabled = false
                editor.isGrammarCheckingEnabled = false
                editor.isAutomaticSpellingCorrectionEnabled = false
                editor.isAutomaticQuoteSubstitutionEnabled = false
                editor.isAutomaticDashSubstitutionEnabled = false
                editor.isAutomaticTextReplacementEnabled = false
                editor.isAutomaticLinkDetectionEnabled = false
                editor.insertionPointColor = Palette.NS.ink
                editor.typingAttributes[.foregroundColor] = Palette.NS.ink
                editor.selectedTextAttributes = [
                    .backgroundColor: NSColor(Palette.accent.opacity(0.22)),
                    .foregroundColor: Palette.NS.ink,
                ]
                let fullLength = (field.stringValue as NSString).length
                editor.selectedRange = NSRange(location: 0, length: fullLength)
                self.answered = targetRequest
                self.pendingFocusRequest = nil
            }
            if window.firstResponder === field.currentEditor() {
                selectNow()
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { selectNow() }
                }
            }
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            pendingFocusRequest = nil
            answered = browser.focusRequest
            let text = field.stringValue

            browser.typed = text
            guard !deleting, let ending = browser.ending else {
                if deleting { browser.stopCompleting() }
                deleting = false
                synced = browser.completed
                return
            }
            deleting = false

            field.stringValue = text + ending
            synced = field.stringValue
            select(from: text.utf16.count, in: field)
        }

        /// The part after the caret, shown as selected, so the next keystroke
        /// replaces it and Return takes it.
        func select(from start: Int, in field: NSTextField) {
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.ink.opacity(0.12)),
                .foregroundColor: Palette.NS.ink,
            ]
            let length = field.stringValue.utf16.count
            guard start <= length else { return }
            let suffix = NSRange(location: start, length: length - start)
            guard Range(suffix, in: field.stringValue) != nil else { return }
            editor.selectedRange = suffix
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy command: Selector
        ) -> Bool {
            switch command {
            case #selector(NSResponder.insertTab(_:)):
                guard let switchToAsk, !textView.hasMarkedText() else { return false }
                pendingFocusRequest = nil
                answered = browser.focusRequest
                switchToAsk()
                return true
            case #selector(NSResponder.insertNewline(_:)):
                let optionHeld = NSApp.currentEvent?.modifierFlags.contains(.option) == true
                browser.submit(inNewTab: optionHeld)
                return true
            case #selector(NSResponder.moveDown(_:)):
                browser.walk(1)
                return true
            case #selector(NSResponder.moveUp(_:)):
                browser.walk(-1)
                return true
            case #selector(NSResponder.deleteWordBackward(_:)):
                // ⌥⌫ over an offered ending lets go of it and takes the last
                // word typed, as it does with no ending there. Left to the
                // text view it would only take the selected ending.
                deleting = true
                let selected = textView.selectedRange()
                guard browser.ending != nil, selected.length > 0,
                      NSMaxRange(selected) == (textView.string as NSString).length
                else { return false }
                textView.delete(nil)
                deleting = true
                textView.deleteWordBackward(nil)
                return true
            case #selector(NSResponder.deleteBackward(_:)),
                 #selector(NSResponder.deleteForward(_:)),
                 #selector(NSResponder.deleteWordForward(_:)):
                deleting = true
                return false
            default:
                return false
            }
        }
    }
}
