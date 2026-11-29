import WebKit

// Pages at 120 Hz, on a screen that can go that fast, like a MacBook Pro's.
//
// WebKit holds a page's animations, and the scrolling it draws itself, to
// about 60 frames a second even on a 120 Hz screen. That's Safari's default
// too, and it is the cheaper one: a page that animates at 120 draws twice as
// often, and in a short test on a 120 Hz MacBook Pro, a page with one CSS
// animation took about half again as much energy (Activity Monitor's 10 → 15).
// A page that is standing still costs nothing either way. So 60 unless
// asked for, in Settings › General.
//
// Off, WebKit's flag is not touched at all: a page gets whatever this Mac's
// WebKit does on its own, the same as Safari.

enum FrameRate {
    /// Settings › General › Pages at 120 Hz.
    ///
    /// Told to every open page at once, but WebKit reads the flag as a page
    /// is made: an open tab is sure to follow only once it is reloaded
    /// (going up, it often does at the next switch to it). Reloading them
    /// all here would lose whatever is typed in them, so it is left.
    @MainActor static var fast = false {
        didSet {
            guard fast != oldValue else { return }
            Web.dropWarmPage()
            if fast {
                for page in Web.pages.allObjects { apply(to: page.configuration.preferences) }
            } else {
                // Only the pages this changed are given WebKit's own rate
                // back; the rest were never touched.
                for preferences in changed.allObjects { set(true, in: preferences) }
                changed.removeAllObjects()
                if let tiles = aggressiveTiles {
                    for page in Web.pages.allObjects {
                        set(false, for: tiles, in: page.configuration.preferences)
                    }
                }
            }
        }
    }

    @MainActor static var retainTiles = true {
        didSet {
            guard retainTiles != oldValue else { return }
            Web.dropWarmPage()
            guard let tiles = aggressiveTiles else { return }
            let want = fast && retainTiles
            for page in Web.pages.allObjects {
                set(want, for: tiles, in: page.configuration.preferences)
            }
        }
    }

    /// The preferences this has taken past 60, so switching off can undo
    /// exactly those and nothing else.
    @MainActor private static let changed = NSHashTable<WKPreferences>.weakObjects()

    /// Before a page's view is made, which is when WebKit reads the flag:
    /// a new tab, one opened by a site, and one woken from sleep.
    @MainActor static func apply(to preferences: WKPreferences) {
        // Always promote `position: fixed` / sticky headers (GitHub, X, Notion,
        // Linear, Reddit, docs) onto GPU compositing layers so WebKit's
        // ScrollingThread scrolls them at 120 FPS without CPU main-thread repaints.
        if let fixed = acceleratedFixedPosition {
            set(true, for: fixed, in: preferences)
        }
        if let tiles = aggressiveTiles {
            set(fast && retainTiles, for: tiles, in: preferences)
        }
        guard fast, let flag = near60 else { return }
        set(false, for: flag, in: preferences)
        changed.add(preferences)
    }

    /// Whether the page holds itself near 60, as its WebKit has it — nil
    /// where this WebKit has no such flag. For the bench.
    static func prefersNear60(_ preferences: WKPreferences) -> Bool? {
        let get = NSSelectorFromString("_isEnabledForFeature:")
        guard let flag = near60, preferences.responds(to: get) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        return unsafeBitCast(preferences.method(for: get), to: Getter.self)(preferences, get, flag)
    }

    // MARK: - WebKit's switches

    private static let allFeatures: [NSObject] = {
        let list = NSSelectorFromString("_features")
        let type: AnyObject = WKPreferences.self
        guard type.responds(to: list),
              let all = type.perform(list)?.takeUnretainedValue() as? [NSObject]
        else { return [] }
        return all
    }()

    /// The switch is one of WebKit's feature flags, the list Safari shows
    /// under Develop › Feature Flags. It isn't in the public framework, so
    /// each step is asked first, and a WebKit without it is left alone.
    private static let near60: NSObject? = allFeatures.first {
        $0.value(forKey: "key") as? String == "PreferPageRenderingUpdatesNear60FPSEnabled"
    }

    private static let acceleratedFixedPosition: NSObject? = allFeatures.first {
        $0.value(forKey: "key") as? String == "AcceleratedCompositingForFixedPositionEnabled"
    }

    private static let aggressiveTiles: NSObject? = allFeatures.first {
        $0.value(forKey: "key") as? String == "AggressiveTileRetentionEnabled"
    }

    private static func set(_ on: Bool, in preferences: WKPreferences) {
        guard let flag = near60 else { return }
        set(on, for: flag, in: preferences)
    }

    private static func set(_ on: Bool, for flag: NSObject, in preferences: WKPreferences) {
        let set = NSSelectorFromString("_setEnabled:forFeature:")
        guard preferences.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, on, flag)
    }
}
