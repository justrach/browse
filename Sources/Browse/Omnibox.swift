import SwiftUI
import AppKit

/// One field, in the middle, and the few places it thinks you mean. It takes
/// addresses and only addresses: type something that isn't a place and it
/// shivers and says so, rather than quietly handing your keystrokes to a
/// search engine.
struct Omnibox: View {
    let browser: Browser
    /// Raised over a page by ⌘L, rather than standing on an empty tab.
    let over: Bool

    /// The field's own height — the 22 of text and 14 of air above and below it
    /// that `OmniboxFieldHost` lays out — so the list can sit below it without
    /// being stacked with it.
    private static let fieldHeight: CGFloat = 22 + 14 * 2

    var body: some View {
        ZStack {
            if over {
                // The page is still there, just out of the way.
                Rectangle()
                    .fill(Palette.ground.opacity(0.74))
                    .ignoresSafeArea()
                    .onTapGesture { browser.dismiss() }
                    .transition(.opacity)
            }

            OmniboxFieldHost(browser: browser, omnibox: browser.omnibox)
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
                .padding(.bottom, 60)
        }
    }
}

private struct OmniboxFieldHost: View {
    let browser: Browser
    let omnibox: OmniboxState

    @State private var shake: CGFloat = 0
    @State private var refused = false

    var body: some View {
        AddressField(
            browser: browser,
            completed: browser.completed,
            typedCount: omnibox.typed.count,
            focusRequest: omnibox.focusRequest,
            openingNewTab: browser.openingNewTab
        )
        .frame(height: 22)
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background {
            ZStack {
                // A slow, almost invisible breath under the field. It is
                // the only thing on an empty tab, and a thing that never
                // moves at all reads as a picture of an app rather than
                // an app. Kept outside any SwiftUI `.shadow` so Core Animation
                // owns the glow without an offscreen pass.
                Breath()

                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Palette.ground)
                    .shadow(color: .black.opacity(0.06), radius: 24, y: 8)
            }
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
private struct OmniboxList: View {
    let browser: Browser
    let omnibox: OmniboxState

    var body: some View {
        let _ = omnibox.faviconTick
        let offers = omnibox.offers
        Group {
            if !offers.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(offers.enumerated()), id: \.element.id) { index, offer in
                        OmniboxRow(offer: offer, typed: omnibox.typed, picked: omnibox.picked == index)
                            .contentShape(Rectangle())
                            .onTapGesture { browser.take(offer) }
                            // Google's answer arrives a beat after the keys: its rows
                            // fade in where they belong rather than appearing at once.
                            .transition(.opacity)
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
        .animation(Motion.quick, value: offers.isEmpty)
    }
}

private struct OmniboxRow: View {
        let offer: Suggestion
        /// What's in the field, for what a suggestion adds to it.
        let typed: String
        /// Where the arrow keys have walked to. The pointer gets its own,
        /// quieter mark, and changes nothing but the look of the row.
        let picked: Bool

        /// A suggested search reads as what it adds: the words already typed
        /// plain, the rest in bold, as a search engine shows it.
        private var words: Text {
            let start = typed.trimmingCharacters(in: .whitespaces)
            let key = offer.key
            guard offer.kind == .google || offer.kind == .searched,
                  !start.isEmpty, key.count > start.count,
                  key.lowercased().hasPrefix(start.lowercased())
            else { return Text(key) }
            let split = key.index(key.startIndex, offsetBy: start.count)
            return Text(key[..<split]).foregroundStyle(Palette.ink.opacity(0.72))
                + Text(key[split...]).fontWeight(.semibold)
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
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)

                if !offer.title.isEmpty {
                    Text(offer.title)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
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
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Palette.ink.opacity(0.06)))
                }
                if offer.kind == .ask {
                    Text("⌘↩")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(Palette.muted.opacity(0.8))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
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

/// The breath under the field: a soft shape of ink, blurred, moved by Core
/// Animation. Animated by SwiftUI, it was drawn again on the main thread
/// every frame for as long as an empty tab was showing — 18% of a core with
/// the window doing nothing (24 Sep 2026). As a layer's shadow, breathed by
/// Core Animation, it is played in the render server and costs the app
/// nothing; and it is a layer, not a second SwiftUI view to build before
/// the first frame.
private struct Breath: NSViewRepresentable {
    /// As dark as the shape it replaces, 5% ink blurred by 26: a shadow of
    /// the same radius comes out at 0.7 of the darkness at equal strength,
    /// measured on pictures of both (24 Sep 2026), so 7%.
    static let strength: Swift.Float = 0.07

    func makeNSView(context: Context) -> NSView { Lung() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Lung: NSView {
        private let glow = CALayer()
        private var breathed: CGSize = .zero

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            glow.shadowOpacity = Breath.strength
            glow.shadowOffset = .zero
            glow.shadowRadius = 26
            layer?.addSublayer(glow)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The ink is the look's: light on a dark window, dark on a light one.
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            effectiveAppearance.performAsCurrentDrawingAppearance { glow.shadowColor = Palette.NS.ink.cgColor }
        }

        override func layout() {
            super.layout()
            guard bounds.size != breathed, bounds.width > 0 else { return }
            breathed = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glow.bounds = bounds
            glow.position = CGPoint(x: bounds.midX, y: bounds.midY)
            glow.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 26, cornerHeight: 26, transform: nil)
            effectiveAppearance.performAsCurrentDrawingAppearance { glow.shadowColor = Palette.NS.ink.cgColor }
            CATransaction.commit()
            // From 0.97 to 1.03, from 0.65 to full, 2.6 s each way, for as
            // long as the field is there.
            let size = CABasicAnimation(keyPath: "transform.scale")
            size.fromValue = 0.97
            size.toValue = 1.03
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.65
            fade.toValue = 1.0
            let both = CAAnimationGroup()
            both.animations = [size, fade]
            both.duration = 2.6
            both.autoreverses = true
            both.repeatCount = .infinity
            both.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(both, forKey: "breath")
        }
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
    let typedCount: Int
    let focusRequest: Int
    let openingNewTab: Bool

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
        let placeholderText = openingNewTab
            ? "Open in a new tab, or ask graff"
            : "Enter a web address, or ask graff"
        context.coordinator.lastOpeningNewTab = openingNewTab
        field.placeholderAttributedString = Self.placeholder(placeholderText)
        return field
    }

    private static func placeholder(_ text: String) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 15.5),
                .foregroundColor: NSColor(Palette.ink.opacity(0.3)),
            ]
        )
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.browser = browser

        if coordinator.lastOpeningNewTab != openingNewTab {
            coordinator.lastOpeningNewTab = openingNewTab
            field.placeholderAttributedString = Self.placeholder(
                openingNewTab ? "Open in a new tab, or ask graff" : "Enter a web address, or ask graff"
            )
        }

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
        var answered = -1
        var pendingFocusRequest: Int?
        /// The last value pushed in from the browser side, so an update can
        /// tell a change worth applying from one it made itself.
        var synced = ""
        var lastOpeningNewTab: Bool?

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
                guard self.pendingFocusRequest == targetRequest else { return }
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
            select(from: text.count, in: field)
        }

        /// The part after the caret, shown as selected, so the next keystroke
        /// replaces it and Return takes it.
        func select(from start: Int, in field: NSTextField) {
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.ink.opacity(0.12)),
                .foregroundColor: Palette.NS.ink,
            ]
            let length = field.stringValue.count
            guard start <= length else { return }
            editor.selectedRange = NSRange(location: start, length: length - start)
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy command: Selector
        ) -> Bool {
            switch command {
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
