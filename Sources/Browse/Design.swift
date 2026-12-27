import SwiftUI
import AppKit

// Lifted from Office Inspiration, with the ground turned white: there the work
// floats on an off-white canvas, here the page *is* the ground and everything
// the browser draws has to get out of its way.
//
// Every colour is a pair — one for a light window, one for a dark — and
// resolves itself against whatever appearance the window has. The window
// takes its appearance from the app, and the app from Settings › Appearance:
// light, dark, or whatever the Mac is doing. Nothing else in the code knows
// which it is. The pairs themselves come from the theme in use (Theme.swift);
// the default one is the white and greys this always was.
enum Palette {
    static let ground = Color(nsColor: NS.ground)
    static let ink = Color(nsColor: NS.ink)             // neutral-900 · neutral-100
    static let muted = Color(nsColor: NS.muted)         // neutral-500
    static let faint = Color(nsColor: NS.faint)         // neutral-300 · neutral-700
    static let hairline = Color(nsColor: NS.hairline)   // neutral-200 · neutral-800
    static let wash = Color(nsColor: NS.wash)           // the live tab
    static let hover = Color(nsColor: NS.hover)         // the one under the pointer
    /// What should stand out: a switch that's on, the button that matters.
    /// The ink, in a theme that has no colour of its own.
    static let accent = Color(nsColor: NS.accent)
    /// Words on the accent.
    static let onAccent = Color(nsColor: NS.onAccent)
    /// The only two that aren't grey: a connection nobody can read on the
    /// way, and one anybody can (see SiteCard.swift).
    static let safe = Color(nsColor: NS.safe)           // green-700 · green-400
    static let unsafe = Color(nsColor: NS.unsafe)       // amber-700 · amber-400

    /// The same colours for the AppKit corners of the app — a text field's
    /// ink, a window's background — which want an NSColor and keep it.
    enum NS {
        static let ground = role(\.ground)
        static let ink = role(\.ink)
        static let muted = role(\.muted)
        static let faint = role(\.faint)
        static let hairline = role(\.hairline)
        static let wash = role(\.wash)
        static let hover = role(\.hover)
        static let accent = NSColor(name: nil) { appearance in
            let colors = Themes.current.colors(dark: dim(appearance))
            return Themes.color(colors.accent ?? colors.ink)
        }
        static let onAccent = NSColor(name: nil) { appearance in
            let colors = Themes.current.colors(dark: dim(appearance))
            return Themes.color(colors.onAccent ?? colors.ground)
        }
        /// The resting traffic lights, drawn by hand when the app is behind.
        static let resting = role(\.faint)
        static let safe = tint(light: (0.08, 0.50, 0.24), dark: (0.29, 0.87, 0.50))
        static let unsafe = tint(light: (0.71, 0.33, 0.04), dark: (0.98, 0.75, 0.14))

        private static func tint(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
            NSColor(name: nil) { appearance in
                let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
            }
        }

        private static func role(_ role: KeyPath<Theme.Colors, String>) -> NSColor {
            NSColor(name: nil) { appearance in Themes.color(role, dark: dim(appearance)) }
        }

        private static func dim(_ appearance: NSAppearance) -> Bool {
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
    }
}

/// A solid continuation of the tab strip, even where a narrow window puts
/// the task over a live web view.
struct TaskBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Palette.ground.overlay(Palette.ink.opacity(scheme == .dark ? 0.055 : 0.078))
    }
}

/// Light, dark, or the Mac's own — the one choice that colours everything.
enum Look: String, CaseIterable, Identifiable {
    case light, dark, system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }

    /// What the app is told to be. Nothing, for "system": the app then
    /// follows the Mac, and changes with it.
    var appearance: NSAppearance? {
        switch self {
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        case .system: return nil
        }
    }

    /// Set on the app rather than on the window, so every panel, alert and
    /// sheet — and every page, which follows the window it is in — agrees.
    ///
    /// Never from inside whatever is happening when it is asked for: the
    /// switch in Settings changes it from within an animation, over a panel
    /// in transition, and re-skinning every window in the middle of that is
    /// how a window ends up with a layer that takes clicks and shows
    /// nothing. The next turn of the run loop is soon enough.
    func apply() {
        let wanted = appearance
        DispatchQueue.main.async {
            guard NSApp.appearance !== wanted, NSApp.appearance?.name != wanted?.name else { return }
            NSApp.appearance = wanted
        }
    }
}

enum Metrics {
    /// The tab strip. The window's title bar is grown to match it so the
    /// traffic lights come down with the tabs — otherwise giving the row room
    /// to breathe just leaves it sitting below three buttons it used to line
    /// up with.
    static let strip: CGFloat = 52
    /// Where the first tab starts. The traffic lights run from 19 to 79 —
    /// measured, not guessed — so this leaves them the same air on their right
    /// that the window gives them on their left.
    static let lights: CGFloat = 100
    /// Back, forward and reload, at the far end of the row beside the
    /// bookmarks: three doors and the air before the next one.
    static let helm: CGFloat = 3 * 26 + 2 * 2 + 8
    /// The same three doors again, in the sidebar, where they sit right of
    /// the lights instead. The column already has 10 of horizontal padding
    /// of its own before this even starts, so this is the lights' own edge
    /// (79) less that padding, plus a sliver of air — not the full breathing
    /// room a tab row gets, because the sidebar's minimum width doesn't have
    /// it to give.
    static let sideLights: CGFloat = 72
    /// The band left at the top when there is no strip: just enough for the
    /// traffic lights to sit in, and nothing else.
    static let bare: CGFloat = 34
    /// Tabs are a fixed width rather than the width of their titles, so the
    /// cross always lands in the same place and the row never rearranges
    /// itself while you read it. They give way when there are too many:
    /// narrower than tabTitled they show their site's mark alone, and they
    /// stop at tabMinWidth, the mark and its air. Past that the row scrolls,
    /// inside its own edges.
    static let tabWidth: CGFloat = 186
    static let tabTitled: CGFloat = 80
    static let tabMinWidth: CGFloat = 36
    static let tabGap: CGFloat = 2
    /// A pinned tab is a square the height of the row, holding one letter.
    static let pinWidth: CGFloat = 30
    /// The square at the end of the row that opens a new page.
    static let plusWidth: CGFloat = 30
    /// Minimum draggable window-handle stretch left after the `+` in a full top tab row.
    static let tabRowHold: CGFloat = 40
    /// The address field, in both the places it shows up.
    static let fieldWidth: CGFloat = 560
    /// The column of titles down the left, in the way that has one.
    static let side: CGFloat = 232
    static let sideMin: CGFloat = 176
    static let sideMax: CGFloat = 440
    /// The agent's column down the right, when it is on (see Agent.swift).
    static let agent: CGFloat = 306
    static let taskHeader: CGFloat = 42
    static let agentMin: CGFloat = 300
    static let agentMax: CGFloat = 640
    /// The measure its talk is held to when it fills the stage (see
    /// AgentColumn.swift).
    static let chat: CGFloat = 868
    /// Keep the controls in a full-page chat and its source on the same row.
    static let chatHeader: CGFloat = 46
    static let chatHeaderInset: CGFloat = 12
}

// One spring for anything that moves between two places, one for anything that
// arrives or leaves. Using the same two everywhere is most of why a thing feels
// like a single piece of software rather than a pile of views.
// When macOS Reduce Motion is on in System Settings, transitions become
// immediate so the interface does not jump or slide.
private final class ReduceMotionCache: @unchecked Sendable {
    static let shared = ReduceMotionCache()

    private let lock = NSLock()
    private var cached: Bool

    private init() {
        cached = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            let next = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            self?.lock.withLock {
                self?.cached = next
            }
        }
    }

    func get() -> Bool {
        lock.withLock { cached }
    }
}

private struct AgentColumnVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var agentColumnVisible: Bool {
        get { self[AgentColumnVisibleKey.self] }
        set { self[AgentColumnVisibleKey.self] = newValue }
    }
}

enum Motion {
    /// Unified transition duration (235 ms) across chrome, panels, and cards.
    static let duration: TimeInterval = 0.235

    /// Non-linear ease-in-out cubic-bezier `(0.42, 0.0, 0.20, 1.0)`: smooth
    /// ease-in ramp from zero velocity into a soft cushioned landing.
    static func curve(duration: TimeInterval = duration) -> Animation {
        .timingCurve(0.42, 0.0, 0.20, 1.0, duration: duration)
    }

    /// Matching Core Animation timing function so AppKit window animations
    /// stay in 120 Hz lockstep with SwiftUI transitions.
    static var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.42, 0.0, 0.20, 1.0)
    }

    /// Evaluates the non-linear ease-in-out cubic-bezier `(0.42, 0.0, 0.20, 1.0)`
    /// at normalized time `progress` (`0...1`) for 120 Hz `CADisplayLink` paths.
    static func ease(_ progress: Double) -> Double {
        if progress <= 0 { return 0 }
        if progress >= 1 { return 1 }

        // Cubic-bezier coefficients for x(u) with P1.x = 0.42, P2.x = 0.20:
        // cx = 3 * 0.42 = 1.26, bx = 3 * (0.20 - 0.42) - 1.26 = -1.92, ax = 1 - cx - bx = 1.66.
        let ax = 1.66
        let bx = -1.92
        let cx = 1.26

        var lo = 0.0
        var hi = 1.0
        var u = progress

        for _ in 0..<8 {
            let x = ((ax * u + bx) * u + cx) * u - progress
            if abs(x) < 1e-6 { break }
            if x < 0 { lo = u } else { hi = u }
            let dx = (3 * ax * u + 2 * bx) * u + cx
            if abs(dx) < 1e-6 {
                u = 0.5 * (lo + hi)
            } else {
                let next = u - x / dx
                u = (next > lo && next < hi) ? next : 0.5 * (lo + hi)
            }
        }

        // y(u) with P1.y = 0.0, P2.y = 1.0 simplifies to u^2 * (3 - 2u).
        return max(0, min(1, u * u * (3 - 2 * u)))
    }

    /// Whether interface transitions should avoid spatial movement, following
    /// the Mac's own Reduce Motion accessibility setting (cached on change).
    static var reduced: Bool {
        ReduceMotionCache.shared.get()
    }

    /// Smooth ease-in-out transition (235 ms) for layout and drawer movement.
    static var glide: Animation? {
        reduced ? .easeInOut(duration: 0.14) : curve()
    }

    /// Non-linear ease-in-out curve for ⌘; Agent & ⌘S Sidebar slides (235 ms):
    /// smooth initial ramp gives WebKit time for its single reflow and lands
    /// cleanly in 120 Hz lockstep with `Motion.timingFunction`.
    static let panelSlideDuration: TimeInterval = duration
    static var panelSlide: Animation? {
        reduced ? .easeInOut(duration: 0.14) : curve(duration: panelSlideDuration)
    }

    /// Ease-in-out transition (235 ms) for list rows and arriving/departing cards.
    static var settle: Animation? {
        reduced ? .easeInOut(duration: 0.14) : curve()
    }

    /// Ease-in-out transition (235 ms) for interactive buttons and sliders.
    static var snappy: Animation? {
        reduced ? .easeInOut(duration: 0.12) : curve()
    }

    /// Ease-in-out transition (235 ms) for stage transitions.
    static var gentle: Animation? {
        reduced ? .easeInOut(duration: 0.16) : curve()
    }

    /// Ease-in-out transition (235 ms) for hover states and micro-feedback.
    static var quick: Animation? {
        reduced ? .easeInOut(duration: 0.14) : curve()
    }

    /// Opacity crossfade using the same non-linear 235 ms ease-in-out curve
    /// (140 ms under Reduce Motion).
    static var fade: Animation {
        reduced ? .easeInOut(duration: 0.14) : curve()
    }
}

/// Live breathing status dot for active agent runs and connected MCP sessions.
/// Animates in the Core Animation render server (`CAAnimationGroup`) with zero
/// per-frame SwiftUI or main-thread work, pausing automatically when offscreen
/// or under macOS Reduce Motion.
struct PulseDot: View {
    var color: Color = Palette.accent
    var size: CGFloat = 6
    var active: Bool = true
    @Environment(\.agentColumnVisible) private var columnVisible

    var body: some View {
        PulseDotView(
            color: NSColor(color),
            size: size,
            pulsing: active && columnVisible && !Motion.reduced
        )
        .frame(width: size * 2.4, height: size * 2.4)
        .accessibilityHidden(true)
    }

    private struct PulseDotView: NSViewRepresentable {
        let color: NSColor
        let size: CGFloat
        let pulsing: Bool

        func makeNSView(context: Context) -> LayerView {
            let view = LayerView()
            updateNSView(view, context: context)
            return view
        }

        func updateNSView(_ view: LayerView, context: Context) {
            view.apply(color: color, size: size, pulsing: pulsing)
        }

        static func dismantleNSView(_ view: LayerView, coordinator: ()) {
            view.stop()
        }

        final class LayerView: NSView {
            private let halo = CALayer()
            private let core = CALayer()
            private var dynamicColor: NSColor = Palette.NS.accent
            private var lastCGColor: CGColor?
            private var dotSize: CGFloat = 0
            private var shouldPulse = false
            private var animating = false

            override init(frame frameRect: NSRect) {
                super.init(frame: frameRect)
                let noAnim: [String: CAAction] = [
                    "bounds": NSNull(),
                    "position": NSNull(),
                    "backgroundColor": NSNull(),
                    "cornerRadius": NSNull(),
                    "hidden": NSNull(),
                ]
                wantsLayer = true
                halo.actions = noAnim
                core.actions = noAnim
                halo.isHidden = true
                layer?.addSublayer(halo)
                layer?.addSublayer(core)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func layout() {
                super.layout()
                layoutLayers()
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                updateAnimation()
            }

            override func viewDidChangeEffectiveAppearance() {
                super.viewDidChangeEffectiveAppearance()
                applyResolvedColor()
            }

            func apply(color: NSColor, size: CGFloat, pulsing: Bool) {
                dynamicColor = color
                applyResolvedColor()
                if dotSize != size {
                    dotSize = size
                    layoutLayers()
                }
                if shouldPulse != pulsing {
                    shouldPulse = pulsing
                    updateAnimation()
                } else if pulsing, !animating, window != nil {
                    updateAnimation()
                }
            }

            func stop() {
                shouldPulse = false
                animating = false
                halo.removeAnimation(forKey: "pulse")
                halo.isHidden = true
            }

            private func applyResolvedColor() {
                var cg: CGColor?
                effectiveAppearance.performAsCurrentDrawingAppearance {
                    cg = dynamicColor.cgColor
                }
                let resolved = cg ?? dynamicColor.cgColor
                guard lastCGColor != resolved else { return }
                lastCGColor = resolved
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                core.backgroundColor = resolved
                halo.backgroundColor = resolved
                CATransaction.commit()
            }

            private func layoutLayers() {
                let d = dotSize
                guard d > 0 else { return }
                let center = CGPoint(x: bounds.midX, y: bounds.midY)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                core.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                core.position = center
                core.cornerRadius = d / 2
                halo.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                halo.position = center
                halo.cornerRadius = d / 2
                CATransaction.commit()
            }

            private func updateAnimation() {
                let want = shouldPulse && window != nil
                guard want else {
                    if animating {
                        animating = false
                        halo.removeAnimation(forKey: "pulse")
                    }
                    halo.isHidden = true
                    return
                }
                halo.isHidden = false
                guard !animating else { return }
                animating = true

                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 1.05
                scale.toValue = 2.3

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.42
                fade.toValue = 0.0

                let group = CAAnimationGroup()
                group.animations = [scale, fade]
                group.duration = 1.35
                group.repeatCount = .infinity
                group.timingFunction = Motion.timingFunction
                halo.add(group, forKey: "pulse")
            }
        }
    }
}

/// Subtle spring press feedback for interactive pills and buttons.
struct TactilePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!Motion.reduced && configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

/// browse's mark, the same as the Dock icon and the website's. The bundle copy is
/// used in packaged builds; a source-tree build can load the original file.
struct BrandMark: View {
    private static let artwork: NSImage? = {
        if let path = Bundle.main.path(forResource: "BrandMark", ofType: "png"),
           let image = NSImage(contentsOfFile: path) { return image }
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Icon/browse.png")
            .standardizedFileURL
        return NSImage(contentsOf: source)
    }()

    var body: some View {
        Group {
            if let artwork = Self.artwork {
                Image(nsImage: artwork).resizable().scaledToFit()
            } else {
                Image(systemName: "globe").resizable().scaledToFit()
            }
        }
        .accessibilityLabel("browse logo")
    }
}

/// Wrong address, said without a dialog: the field shivers and stops.
struct Shake: GeometryEffect {
    var travel: CGFloat

    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard !Motion.reduced else { return ProjectionTransform(.identity) }
        // Three there-and-backs, tapering to nothing, so it settles rather than
        // stopping mid-swing.
        let decay = 1 - travel
        return ProjectionTransform(
            CGAffineTransform(translationX: sin(travel * .pi * 6) * 7 * decay, y: 0)
        )
    }
}

/// What's picked, raised off the column: a crisp, tactile elevated pill with
/// clean contrast in both Light and Dark appearances — never a hollow wireframe.
struct Raised: View {
    let corner: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let dark = scheme == .dark
        shape
            .fill(dark ? Color.white.opacity(0.10) : Color.white.opacity(0.92))
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [.white.opacity(0.18), .white.opacity(0.05)]
                            : [.black.opacity(0.06), .black.opacity(0.09)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: .black.opacity(dark ? 0.22 : 0.06),
                radius: dark ? 4 : 3,
                y: 1
            )
    }
}

/// The page's colour, made into the sidebar's: laid over the glass, so the
/// column reads as the page carried on under frosted glass rather than a
/// panel painted beside it. A quiet colour — a cream, a white, a near-black —
/// goes on nearly solid; a loud one (a brand's red, a saturated blue) lets
/// more of the glass through, so it colours the column without shouting.
/// `dark` is whether what's seen ends up dark enough to want light words.
struct PageTint: Equatable {
    let color: NSColor
    let strength: Double
    let dark: Bool

    init?(_ hue: NSColor?, over scheme: ColorScheme) {
        guard let c = hue?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { return nil }
        let (r, g, b) = (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        let top = max(r, g, b), bottom = min(r, g, b)
        let saturation = top == 0 ? 0 : (top - bottom) / top
        strength = 0.86 - 0.36 * saturation
        // What shows through the rest: the glass, about as light as the
        // window it's in.
        let glass = scheme == .dark ? 0.12 : 0.94
        let seen = (0.299 * r + 0.587 * g + 0.114 * b) * strength + glass * (1 - strength)
        // Never flip a Dark Mode window frame into bright white chrome (e.g. dark SPAs
        // whose unpainted WebKit underPageBackgroundColor defaults to #FFFFFF, or sites
        // that hardcode a light theme-color without dark-mode support).
        if scheme == .dark, seen >= 0.5 { return nil }
        dark = seen < 0.5
        color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    /// Laid over the glass: the colour, and a sheen of light down from the
    /// top, as on the rest of the app's glass (Raised).
    var wash: some View {
        ZStack {
            Color(nsColor: color).opacity(strength)
            LinearGradient(
                colors: [.white.opacity(dark ? 0.05 : 0.18), .clear],
                startPoint: .top, endPoint: .center
            )
        }
    }
}

/// Behind the sidebar: the desktop, blurred, as a Mac's own sidebars show
/// it, with the theme's ground laid over so every theme still reads as
/// itself — only lighter. `dark`, when a page's colour asks for it, is the
/// blur's own appearance, so a dark page's column isn't frosted white.
struct SideGlass: NSViewRepresentable {
    var dark: Bool?

    final class Coordinator {
        var hasApplied = false
        var appliedDark: Bool?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        let coord = context.coordinator
        guard !coord.hasApplied || coord.appliedDark != dark else { return }
        coord.hasApplied = true
        coord.appliedDark = dark
        view.appearance = dark.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
    }
}

/// Behind-window frosted glass partitioned around an interior cutout so zero
/// `NSVisualEffectView` pixels sit behind the opaque `WKWebView` stage.
struct WindowChromeGlass: NSViewRepresentable {
    var dark: Bool?
    var cutout: NSEdgeInsets?

    final class Coordinator {
        var hasApplied = false
        var appliedDark: Bool?
        var appliedCutout: NSEdgeInsets?
    }

    final class HostView: NSView {
        private let topView = HostView.makeGlass()
        private let bottomView = HostView.makeGlass()
        private let leftView = HostView.makeGlass()
        private let rightView = HostView.makeGlass()

        private var hasAppearance = false
        private var currentDark: Bool?
        private var currentCutout: NSEdgeInsets?
        private var lastBounds: CGRect = .zero

        override var isFlipped: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            addSubview(topView)
            addSubview(bottomView)
            addSubview(leftView)
            addSubview(rightView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        private static func makeGlass() -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .sidebar
            view.blendingMode = .behindWindow
            view.state = .followsWindowActiveState
            return view
        }

        override func layout() {
            super.layout()
            guard bounds != lastBounds else { return }
            lastBounds = bounds
            layoutPanels()
        }

        func apply(dark: Bool?, cutout: NSEdgeInsets?) {
            if !hasAppearance || currentDark != dark {
                hasAppearance = true
                currentDark = dark
                let appearance = dark.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
                topView.appearance = appearance
                bottomView.appearance = appearance
                leftView.appearance = appearance
                rightView.appearance = appearance
            }
            currentCutout = cutout
            lastBounds = bounds
            layoutPanels()
        }

        private func layoutPanels() {
            let w = bounds.width
            let h = bounds.height
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            guard w > 0, h > 0 else {
                topView.isHidden = true
                bottomView.isHidden = true
                leftView.isHidden = true
                rightView.isHidden = true
                return
            }

            guard let cutout = currentCutout,
                  (w - cutout.left - cutout.right) > 1,
                  (h - cutout.top - cutout.bottom) > 1
            else {
                topView.isHidden = false
                topView.frame = bounds
                bottomView.isHidden = true
                leftView.isHidden = true
                rightView.isHidden = true
                return
            }

            let t = max(0, min(h, cutout.top))
            let b = max(0, min(h - t, cutout.bottom))
            let l = max(0, min(w, cutout.left))
            let r = max(0, min(w - l, cutout.right))
            let midH = max(0, h - t - b)

            topView.isHidden = t <= 0
            topView.frame = CGRect(x: 0, y: 0, width: w, height: t)

            bottomView.isHidden = b <= 0
            bottomView.frame = CGRect(x: 0, y: h - b, width: w, height: b)

            leftView.isHidden = l <= 0 || midH <= 0
            leftView.frame = CGRect(x: 0, y: t, width: l, height: midH)

            rightView.isHidden = r <= 0 || midH <= 0
            rightView.frame = CGRect(x: w - r, y: t, width: r, height: midH)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        let coord = context.coordinator
        guard !coord.hasApplied || coord.appliedDark != dark || !Self.sameInsets(coord.appliedCutout, cutout) else {
            return
        }
        coord.hasApplied = true
        coord.appliedDark = dark
        coord.appliedCutout = cutout
        view.apply(dark: dark, cutout: cutout)
    }

    private static func sameInsets(_ a: NSEdgeInsets?, _ b: NSEdgeInsets?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?):
            return x.top == y.top && x.left == y.left && x.bottom == y.bottom && x.right == y.right
        default: return false
        }
    }
}

/// A crisp, high-contrast keyboard keycap badge — legible in light mode, dark
/// mode, and over page-tinted sidebars alike.
struct ShortcutBadge: View {
    let keys: String
    var active: Bool = false

    var body: some View {
        Text(keys)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(active ? Palette.ink : Palette.ink.opacity(0.84))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .frame(minWidth: 20, minHeight: 19)
            .background(
                Palette.ink.opacity(active ? 0.13 : 0.085),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Palette.ink.opacity(active ? 0.26 : 0.18), lineWidth: 0.75)
            )
            .fixedSize()
    }
}

/// Vector mark from NanoHarness (`apps/nano/assets/icons/harness-logo.svg`):
/// the open ink C-ring, `</>` code brackets, and six pixel fragments.
/// Rendered into a reusable template `NSImage` so re-renders never execute SwiftUI
/// `Canvas` path commands on the main thread.
struct GraffMark: View {
    var size: CGFloat = 16
    var color: Color = Palette.ink

    private static let templateImage: NSImage = {
        let side: CGFloat = 64
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            let s = min(rect.width, rect.height) / 1000.0
            let ox = (rect.width - 1000.0 * s) * 0.5
            let oy = (rect.height - 1000.0 * s) * 0.5
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: ox + x * s, y: oy + y * s)
            }

            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Open outer C-ring.
            let ring = NSBezierPath()
            ring.move(to: pt(778, 275))
            ring.curve(to: pt(418, 205), controlPoint1: pt(678, 180), controlPoint2: pt(545, 160))
            ring.curve(to: pt(222, 526), controlPoint1: pt(272, 255), controlPoint2: pt(212, 389))
            ring.curve(to: pt(531, 814), controlPoint1: pt(234, 700), controlPoint2: pt(371, 812))
            ring.curve(to: pt(794, 722), controlPoint1: pt(650, 817), controlPoint2: pt(733, 772))
            ring.lineWidth = 108 * s
            ring.lineCapStyle = .round
            ring.lineJoinStyle = .round
            ring.stroke()

            // Center `</>` code brackets.
            let code = NSBezierPath()
            code.move(to: pt(456, 457))
            code.line(to: pt(383, 500))
            code.line(to: pt(456, 543))
            code.move(to: pt(536, 437))
            code.line(to: pt(493, 563))
            code.move(to: pt(578, 457))
            code.line(to: pt(651, 500))
            code.line(to: pt(578, 543))
            code.lineWidth = 50 * s
            code.lineCapStyle = .round
            code.lineJoinStyle = .round
            code.stroke()

            // Six pixel fragments along the open trailing edge.
            let pixels: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (802, 455, 27, 4),
                (849, 495, 38, 5),
                (790, 552, 48, 6),
                (860, 574, 23, 4),
                (823, 630, 34, 5),
                (893, 662, 18, 3),
            ]
            for (x, y, w, r) in pixels {
                let fragment = NSRect(x: ox + x * s, y: oy + y * s, width: w * s, height: w * s)
                let radius = r * s
                NSBezierPath(roundedRect: fragment, xRadius: radius, yRadius: radius).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()

    var body: some View {
        Image(nsImage: Self.templateImage)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Subtle, GPU-composited Dia / Apple Liquid Glass ambient shimmer rim for a
/// floating card:
/// - `working`: softly glides a diffused luminous edge highlight around the
///   10pt squircle rim while graff is actively working with the page.
/// - `settling`: sweeps a brief frosted sheen across the trailing edge during
///   sidebar/panel layout transitions so one-shot WebKit reflows feel fluid.
struct PageShimmerRim: View {
    let corner: CGFloat
    let dark: Bool
    let working: Bool
    let settling: Bool

    @State private var sweep: CGFloat = -0.35

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack {
            if working {
                ShimmerRimLayerView(corner: corner, dark: dark, active: true, reduced: Motion.reduced)
                    .transition(.opacity)
            }

            if settling {
                // Soft trailing-edge frosted shimmer that smooths over the
                // single-pass WebKit reflow when panels slide open or shut.
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: max(0, sweep - 0.35)),
                        .init(color: Color.white.opacity(dark ? 0.08 : 0.42), location: max(0, min(1, sweep))),
                        .init(color: .clear, location: min(1, sweep + 0.35)),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .clipShape(shape)
                .transition(.opacity)
                .onAppear {
                    guard !Motion.reduced else { return }
                    sweep = 0.25
                    withAnimation(Motion.fade) {
                        sweep = 1.25
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .animation(Motion.fade, value: working)
        .animation(Motion.fade, value: settling)
    }
}

private struct ShimmerRimLayerView: NSViewRepresentable {
    let corner: CGFloat
    let dark: Bool
    let active: Bool
    let reduced: Bool

    func makeNSView(context: Context) -> ShimmerRimNSView {
        ShimmerRimNSView()
    }

    func updateNSView(_ view: ShimmerRimNSView, context: Context) {
        view.configure(corner: corner, dark: dark, active: active, reduced: reduced)
    }
}

/// CoreAnimation conic border rotated in WindowServer so active tabs shimmer
/// smoothly at 120 Hz without SwiftUI frame updates or offscreen `.drawingGroup`.
private final class ShimmerRimNSView: NSView {
    private static let spinKey = "pageShimmerSpin"

    private let rimContainer = CALayer()
    private let conicLayer = CAGradientLayer()
    private let maskRoot = CALayer()
    private let outerMask = CAShapeLayer()
    private let innerMask = CAShapeLayer()

    private var corner: CGFloat = -1
    private var dark: Bool?
    private var active = false
    private var reduced = false
    private var lastAccent: CGColor?
    private var lastBounds: CGRect = .zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let noAnim: [String: CAAction] = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "cornerRadius": NSNull(),
            "colors": NSNull(),
            "strokeColor": NSNull(),
            "path": NSNull(),
            "sublayers": NSNull(),
        ]
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.actions = noAnim

        rimContainer.actions = noAnim
        conicLayer.type = .conic
        conicLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        conicLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        conicLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        conicLayer.locations = [0, 0.3333, 0.6667, 1.0]
        conicLayer.actions = noAnim

        maskRoot.actions = noAnim
        outerMask.fillColor = nil
        outerMask.lineWidth = 2.5
        outerMask.actions = noAnim
        innerMask.fillColor = nil
        innerMask.lineWidth = 1.25
        innerMask.strokeColor = NSColor.white.cgColor
        innerMask.actions = noAnim

        maskRoot.addSublayer(outerMask)
        maskRoot.addSublayer(innerMask)
        rimContainer.addSublayer(conicLayer)
        rimContainer.mask = maskRoot
        layer?.addSublayer(rimContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(corner: CGFloat, dark: Bool, active: Bool, reduced: Bool) {
        let accent = resolvedAccent(dark: dark)
        let appearanceChanged = self.dark != dark || lastAccent != accent
        let geometryChanged = self.corner != corner
        let stateChanged = self.active != active || self.reduced != reduced

        guard appearanceChanged || geometryChanged || stateChanged else { return }

        self.dark = dark
        self.active = active
        self.reduced = reduced
        self.lastAccent = accent

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if geometryChanged {
            self.corner = corner
            layer?.cornerRadius = corner
            updatePaths(force: true)
        }

        if appearanceChanged {
            conicLayer.colors = Self.gradientColors(dark: dark, accent: accent)
            outerMask.strokeColor = NSColor.white.withAlphaComponent(dark ? 0.28 : 0.22).cgColor
        }

        CATransaction.commit()
        syncAnimation()
    }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updatePaths(force: true)
        CATransaction.commit()
        syncAnimation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        conicLayer.contentsScale = window?.backingScaleFactor ?? 2
        syncAnimation()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        conicLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    private func updatePaths(force: Bool) {
        guard force || bounds != lastBounds else { return }
        lastBounds = bounds
        rimContainer.frame = bounds
        maskRoot.frame = bounds
        outerMask.frame = bounds
        innerMask.frame = bounds

        guard bounds.width > 0, bounds.height > 0 else {
            outerMask.path = nil
            innerMask.path = nil
            conicLayer.bounds = .zero
            return
        }

        let diameter = ceil(hypot(bounds.width, bounds.height)) + 4
        conicLayer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        conicLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)

        outerMask.path = strokePath(inset: 1.25)
        innerMask.path = strokePath(inset: 0.625)
    }

    private func strokePath(inset: CGFloat) -> CGPath? {
        let rect = bounds.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let r = max(0, min(corner - inset, min(rect.width, rect.height) / 2))
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private func syncAnimation() {
        guard active, !reduced, window != nil, bounds.width > 0, bounds.height > 0 else {
            conicLayer.removeAnimation(forKey: Self.spinKey)
            conicLayer.transform = (active && reduced)
                ? CATransform3DMakeRotation(.pi / 4, 0, 0, 1)
                : CATransform3DIdentity
            return
        }
        conicLayer.transform = CATransform3DIdentity
        if conicLayer.animation(forKey: Self.spinKey) == nil {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0.0
            spin.toValue = Double.pi * 2.0
            spin.duration = 3.6
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            conicLayer.add(spin, forKey: Self.spinKey)
        }
    }

    private func resolvedAccent(dark: Bool) -> CGColor {
        var resolved: NSColor?
        if let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) {
            appearance.performAsCurrentDrawingAppearance {
                resolved = Palette.NS.accent.usingColorSpace(.sRGB) ?? Palette.NS.accent
            }
        }
        return (resolved ?? Palette.NS.accent).cgColor
    }

    private static func gradientColors(dark: Bool, accent: CGColor) -> [CGColor] {
        let edge = dark
            ? NSColor.white.withAlphaComponent(0.03).cgColor
            : NSColor.black.withAlphaComponent(0.02).cgColor
        let accentColor = (NSColor(cgColor: accent) ?? .controlAccentColor)
            .withAlphaComponent(dark ? 0.50 : 0.42).cgColor
        let secondary = (dark
            ? NSColor(srgbRed: 0.56, green: 0.78, blue: 1.0, alpha: 0.42)
            : NSColor(srgbRed: 0.36, green: 0.62, blue: 0.98, alpha: 0.34)).cgColor
        return [edge, accentColor, secondary, edge]
    }
}
