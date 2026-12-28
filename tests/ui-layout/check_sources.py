#!/usr/bin/env python3
"""Static UI artifact & layout regression guardrails for browse."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = ROOT / "Sources" / "Browse"

failures: list[str] = []


def check(cond: bool, msg: str) -> None:
    if cond:
        print(f"PASS: {msg}")
    else:
        print(f"FAIL: {msg}", file=sys.stderr)
        failures.append(msg)


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


# 1. Pill, Quick, and WelcomePanel.Big must lock text to single-line fixedSize
#    so capsule buttons never wrap into vertical single-letter columns.
settings = read("Sources/Browse/Settings.swift")
pill_match = re.search(r"struct Pill: View \{.*?\n\}", settings, re.S)
check(
    pill_match is not None
    and ".lineLimit(1)" in pill_match.group(0)
    and ".fixedSize()" in pill_match.group(0),
    "Settings.Pill enforces .lineLimit(1) and .fixedSize()",
)

plate = read("Sources/Browse/Plate.swift")
quick_match = re.search(r"struct Quick: View \{.*?\n\}", plate, re.S)
check(
    quick_match is not None
    and ".lineLimit(1)" in quick_match.group(0)
    and ".fixedSize()" in quick_match.group(0),
    "Plate.Quick enforces .lineLimit(1) and .fixedSize()",
)

welcome = read("Sources/Browse/Welcome.swift")
big_match = re.search(r"private struct Big: View \{.*?\n    \}", welcome, re.S)
check(
    big_match is not None
    and ".lineLimit(1)" in big_match.group(0)
    and ".fixedSize()" in big_match.group(0),
    "WelcomePanel.Big enforces .lineLimit(1) and .fixedSize()",
)

# 2. Plate.Line descriptions must not truncate to 3 lines.
line_match = re.search(r"struct Line<Control: View>: View \{.*?\n\}", plate, re.S)
check(
    line_match is not None and ".lineLimit(3)" not in line_match.group(0),
    "Plate.Line detail text does not truncate at 3 lines",
)

# 3. No GooeyTabBridge or gutter Bézier loops anywhere in Sources/Browse/.
all_swift = "\n".join(p.read_text(encoding="utf-8") for p in SRC.glob("*.swift"))
check(
    "GooeyTabBridge" not in all_swift,
    "No GooeyTabBridge gutter artifact present in Sources/Browse/",
)

# 4. AgentColumn ScrollView must not apply full-view .mask(...) (120 FPS guard).
agent_col = read("Sources/Browse/AgentColumn.swift")
said_match = re.search(r"private var said: some View \{.*?\n    \}", agent_col, re.S)
said_code = ""
if said_match is not None:
    said_code = "\n".join(
        line for line in said_match.group(0).splitlines()
        if not line.lstrip().startswith("//")
    )
check(
    said_match is not None and ".mask(" not in said_code and ".mask {" not in said_code,
    "AgentColumn.said avoids offscreen ScrollView .mask(...) for 120 FPS chat scrolling",
)

# 5. Keep both chat titles on one line without a wrapping 'harness' pill.
chat_heading = read("Sources/Browse/ChatHeading.swift")
agent_heading = re.search(r"private var taskMenu: some View.*?\n    \}", agent_col, re.S)
check(
    agent_heading is not None and ".lineLimit(1)" in agent_heading.group(0)
    and ".lineLimit(1)" in chat_heading
    and 'Text("harness")' not in agent_col + chat_heading,
    "Sidebar and full-page chat headings stay on one line without a harness badge",
)

# 6. TabPaletteView must clip its card container and bound its preview height.
tab_overview = read("Sources/Browse/TabOverview.swift")
check(
    ".clipShape(cardShape)" in tab_overview and ".frame(height: 234)" in tab_overview,
    "TabPaletteView clips its card cleanly and bounds sneak-peek height",
)

# 7. CHANGELOG.md structure check: has Unreleased + valid dated version headers + no duplicates.
changelog = read("CHANGELOG.md")
check("## Unreleased" in changelog, "CHANGELOG.md contains ## Unreleased section")
versions = re.findall(r"^## (\d+\.\d+\.\d+)(?: \([^)\n]+\))? — \d{1,2} [A-Z][a-z]+ \d{4}$", changelog, re.M)
check(len(versions) >= 5, f"CHANGELOG.md lists dated release sections (found {len(versions)})")
check(len(versions) == len(set(versions)), "CHANGELOG.md has no duplicate release version headings")

# 8. ⌘; / ⇧⌘; agent shortcuts must supersede Edit › Spelling and Grammar & web pages.
shortcuts_src = read("Sources/Browse/Shortcuts.swift")
app_src = read("Sources/Browse/App.swift")
tab_src = read("Sources/Browse/Tab.swift")
composer_src = read("Sources/Browse/NanoComposerField.swift")
check(
    "class MenuKeySanitizer" in shortcuts_src
    and "checkSpelling:" in shortcuts_src
    and "showGuessPanel:" in shortcuts_src
    and "MenuKeySanitizer.shared.start()" in app_src,
    "MenuKeySanitizer strips conflicting macOS Edit › Spelling (⌘; / ⌘:) shortcuts",
)
check(
    "isAgentToggle(event)" in tab_src and "isAgentToggle(event)" in composer_src,
    "PageView and NanoTextView intercept performKeyEquivalent for ⌘; / ⇧⌘;",
)

# 9. Full Disk Access flow auto-registers browse in SystemPolicyAllFiles list.
browser_src = read("Sources/Browse/Browser.swift")
import_panel_src = read("Sources/Browse/ImportPanel.swift")
check(
    "func registerForFullDiskAccessList()" in browser_src
    and "Browser.registerForFullDiskAccessList()" in import_panel_src,
    "Full Disk Access flow auto-registers browse in System Settings list",
)

# 10. Password Vault security guardrails: device-only Keychain, fail-closed auth, 0o700 import snapshots.
vault_src = read("Sources/Browse/Vault.swift")
import_src = read("Sources/Browse/Import.swift")
safari_import_src = read("Sources/Browse/SafariImport.swift")
check(
    "kSecAttrAccessibleWhenUnlockedThisDeviceOnly" in vault_src
    and "LAError.passcodeNotSet" in vault_src,
    "Vault stores secrets WhenUnlockedThisDeviceOnly and fails closed on LAError",
)
check(
    "0o700" in import_src and "0o700" in safari_import_src,
    "Browser import temporary directories enforce owner-only 0o700 permissions",
)

# 11. ⌘L must always belong to the browser and focus + select-all reliably on window attach.
omnibox_src = read("Sources/Browse/Omnibox.swift")
check(
    'BrowserCommand(.openAddress, .file, "Open Address…", KeyCombo("l", command: true), alwaysOurs: true)' in shortcuts_src
    and "class FocusableAddressField" in omnibox_src
    and "viewDidMoveToWindow()" in omnibox_src
    and "fulfillPendingFocus" in omnibox_src,
    "⌘L is alwaysOurs and FocusableAddressField reliably focuses & selects all on mount",
)

# 12. Dark Mode PageTint guard, image paste in NanoTextView, and Fast/Ultra Fast service tiers.
design_src = read("Sources/Browse/Design.swift")
agent_src = read("Sources/Browse/Agent.swift")
check(
    "if scheme == .dark, seen >= 0.5 { return nil }" in design_src,
    "PageTint never flips a Dark Mode window frame into bright white chrome",
)
check(
    "override func paste(_ sender: Any?)" in composer_src
    and "struct PastedImage:" in agent_src
    and "enum ServiceTier:" in agent_src
    and "serviceTierBar" in agent_col,
    "graff composer supports image pasting (⌘V) and Standard / Fast / Ultra Fast speed modes",
)

# 13. Universal 120 FPS scroll fast-path guardrails (matches Browse.ScrollFastPath).
forms_src = read("Sources/Browse/Forms.swift")
swipe_src = read("Sources/Browse/Swipe.swift")
shield_src = read("Sources/Browse/Shield.swift")
status_src = read("Sources/Browse/StatusLine.swift")
autoscroll_src = read("Sources/Browse/AutoScroll.swift")
selection_src = read("Sources/Browse/SelectionBar.swift")
stage_src = read("Sources/Browse/Stage.swift")
check(
    "function passwordInput(visible, interactive)" in forms_src
    and "var liveInputs = document.getElementsByTagName('input')" in forms_src
    and "var count = liveInputs.length" in forms_src
    and 'querySelectorAll(\'input[type="password"]\')' not in all_swift,
    "No full-DOM querySelectorAll('input[type=\"password\"]') anywhere in Sources/Browse/",
)
mutation_files = sorted(
    p.name for p in SRC.glob("*.swift")
    if "new MutationObserver" in p.read_text(encoding="utf-8")
)
check(
    mutation_files == ["Forms.swift", "Frames.swift", "StoreRelay.swift"],
    f"Only audited, fast-bailed MutationObservers exist in Sources/Browse/ (found {mutation_files})",
)
framerate_src = read("Sources/Browse/FrameRate.swift")
tab_scroll_src = read("Sources/Browse/Tab.swift")
check(
    "pruneSlowGlobalCosmetics" in shield_src
    and '"[id^=' not in shield_src
    and "addEventListener('wheel'" not in swipe_src
    and "addEventListener('scroll'" not in swipe_src
    and "removeEventListener('wheel', stop" in autoscroll_src
    and "removeEventListener('scroll', hide" in selection_src
    and "removeEventListener('scroll', moved" in forms_src
    and "event.clientX === lastX && event.clientY === lastY" in status_src
    and "layer?.shadowPath" in stage_src
    and "opaqueOcclusion.isOpaque = true" in stage_src
    and "AcceleratedCompositingForFixedPositionEnabled" in framerate_src
    and "addEventListener('scrollend'" in tab_scroll_src,
    "Universal 120 FPS scroll fast path: zero permanent wheel/capture-scroll listeners, stationary-cursor hover filter, GPU fixed-position compositing, opaque backdrop occlusion, trailing-edge scrollend ScrollRelay",
)

# 14. Strict modal overlay mutual exclusion (⌘K + ⌘Y can never stack; matches Browse.OverlayMutex).
browser_delegates_src = read("Sources/Browse/BrowserDelegates.swift") if (ROOT / "Sources/Browse/BrowserDelegates.swift").exists() else ""
browser_src = read("Sources/Browse/Browser.swift") + ("\n" + browser_delegates_src if browser_delegates_src else "")
app_src = read("Sources/Browse/App.swift")
required_overlay_guards = [
    "dismissOverlays(keeping: .switcher)",
    "dismissOverlays(keeping: .history)",
    "dismissOverlays(keeping: .downloads)",
    "dismissOverlays(keeping: .settings)",
    "dismissOverlays(keeping: .bookmarks)",
    "dismissOverlays(keeping: .shortcuts)",
    "dismissOverlays(keeping: .passwords)",
    "dismissOverlays(keeping: .importing)",
    "dismissOverlays(keeping: .reviewing)",
    "dismissOverlays(keeping: .tabCycle)",
    "dismissOverlays(keeping: .welcome)",
    "dismissOverlays(keeping: .address)",
]
missing_guards = [g for g in required_overlay_guards if g not in browser_src]
check(
    not missing_guards and "!browser.hasModalOverlay" in app_src,
    f"All 12 modal overlays enforce mutual exclusion via dismissOverlays(keeping:) (missing: {missing_guards})",
)

# 15. Hover stability (matches Browse.HoverStability): no hover↔scrollTo feedback
# loops, no bouncy anchor: .center on selection change, and no hover row-height reflow.
recall_src = read("Sources/Browse/Recall.swift")
passwords_src = read("Sources/Browse/Passwords.swift")
check(
    "proxy.scrollTo(id, anchor: .center)" not in tab_overview
    and ".onChange(of: state.keyboardScrollTick)" in tab_overview
    and not re.search(r"(?m)^\s*if hovering\b", tab_overview)
    and not re.search(r"(?m)^\s*if hovering\b", recall_src)
    and not re.search(r"(?m)^\s*if hovering\b", passwords_src),
    "Hover stability: keyboard-only scrollTo (no hover↔scrollTo loop) and fixed-slot opacity rows in TabOverview, Recall, and Passwords",
)

# 16. Escape-key termination (matches Browse.EscapeTermination): no modal traps.
check(
    "if browser.bookmarksOpen {" in app_src
    and "if browser.welcoming {" in app_src
    and "if !browser.recallHunt.isEmpty {" in app_src
    and "!browser.hasModalOverlay" in app_src,
    "Escape-key termination: Escape dismisses bookmarksOpen, welcoming, and History search query before closing",
)

# 17. Agent Tab Group isolation, ⌘+click foreground policy, and 2-hour UpdatePolicy.
tab_src = read("Sources/Browse/Tab.swift")
updater_src = read("Sources/Browse/Updater.swift")
check(
    "var isAgentTab: Bool { agentGroup != nil && pin == nil }" in tab_src
    and "func clearAgentTabs()" in browser_src
    and "!$0.isAgentTab" in browser_src
    and "tab.agentGroup = nil" in browser_src,
    "AgentTabGroup: pinned promotion, clearLoose/clearAgentTabs isolation, and child inheritance",
)
check(
    "foreground: !action.modifierFlags.contains(.shift)" in browser_src
    and "let background = action.modifierFlags.contains(.command) && action.modifierFlags.contains(.shift)" in browser_src,
    "LinkModifiers: ⌘+click opens foreground tab and ⌘⇧+click opens background tab across normal & target=_blank links",
)
check(
    "found.build > Updater.build" in updater_src
    and "static let checkInterval: TimeInterval = 60 * 60 * 2" in updater_src
    and "snoozedBuild != release.build" in updater_src,
    "UpdatePolicy: 2-hour cadence, strict monotonic build check, and per-build banner snooze",
)
prefs_src = read("Sources/Browse/Prefs.swift")
check(
    "func beginLiveResize()" in tab_scroll_src
    and "func beginSlide(deltaWidth:" in tab_scroll_src
    and "pinnedSlideWidth" in stage_src
    and "BackdropShadowView(" in agent_col
    and "agentWarm" in app_src
    and "narrowForAgent" in app_src
    and "animatingWindowForAgent" in app_src
    and "Motion.panelSlide" in app_src
    and "panelSlideDuration" in design_src
    and "commitAgentWidth()" in agent_col
    and "isDraggingAgentWidth" in prefs_src
    and "window.animator().setFrame(" in app_src
    and ".padding(.leading, chrome.width)" in app_src
    and ".padding(.trailing, agentTrailing)" in app_src
    and "roomedAgent" not in app_src
    and "agentRoom" not in app_src
    and "ZStack(alignment: .topTrailing)" in app_src,
    "120 FPS lockstep single-reflow sidebar & Agent slide/resize: 0.36s zero-overshoot Motion.panelSlide, pinnedSlideWidth (1 reflow), warm AgentColumn + O(1) BackdropShadowView, threshold-only narrowForAgent",
)

# 18. Onboarding flow invariants (matches Browse.OnboardingFlow).
welcome_research_src = read("Sources/Browse/WelcomeResearch.swift")
check(
    "browser.prefs.welcomed = true" in app_src
    and "DragStrip()" in welcome
    and "private func scanSources()" in welcome
    and "hasApplicableSelection(for:" in welcome
    and "done = !anyFailure" in welcome
    and 'Button("Skip this step")' not in welcome
    and 'Pill("Check again")' in welcome_research_src
    and "didBecomeActiveNotification" in welcome,
    "OnboardingFlow: Esc persists welcomed=true, draggable window band, async source scan, retryable partial import, single Continue CTA, live default-browser refresh",
)

# 19. Calmer MemoryPolicy & UX pass invariants (matches Browse.MemoryPolicy).
sleep_src = read("Sources/Browse/Sleep.swift")
aside_src = read("Sources/Browse/AsideBar.swift")
sitecard_src = read("Sources/Browse/SiteCard.swift")
tabbar_src = read("Sources/Browse/TabBar.swift")
side_src = read("Sources/Browse/Side.swift")
tabcycle_src = read("Sources/Browse/TabCycleHUD.swift")
check(
    "case relaxed" in prefs_src
    and "case balanced" in prefs_src
    and "case low" in prefs_src
    and "case .balanced: return 6" in sleep_src
    and "case .balanced: return 5 * 60" in sleep_src
    and "case .balanced: return 30 * 60" in sleep_src
    and "pinned to graff" in sleep_src
    and "attached to graff" in sleep_src
    and "lastMemoryWarning" in sleep_src
    and "TabPreviewCache.shared.trim()" in sleep_src
    and "sleepingTabs" in sleep_src,
    "MemoryPolicy: Relaxed/Balanced/Low RAM thresholds, agent-attached protection, pressure debouncing, and bitmap cache trimming",
)
check(
    ".opacity(showCopy ? 1 : 0)" in aside_src
    and "shield.isPaused" in sitecard_src
    and "copyAddress(of: tab)" in tabbar_src
    and "setResizeCursor(false)" in side_src
    and "setResizeCursor(false)" in agent_col
    and "hiddenBefore" in tabcycle_src
    and "submit(inNewTab:" in omnibox_src,
    "UX pass: zero-reflow AsideBar hover, SiteCard shield toggle, non-switching tab copy, balanced resize cursors, sliding Ctrl-Tab window, Option+Return new tab",
)

# 20. UX Tiers 1-3 + Search UX ports invariants.
reader_src = read("Sources/Browse/Reader.swift")
loot_src = read("Sources/Browse/Loot.swift")
bookmarks_src = read("Sources/Browse/Bookmarks.swift")
bookmarks_bar_src = read("Sources/Browse/BookmarksBar.swift")
float_src = read("Sources/Browse/Float.swift")
spaces_src = read("Sources/Browse/Spaces.swift")
imagemenu_src = read("Sources/Browse/ImageMenu.swift")
check(
    "final class ActiveDownload" in loot_src
    and "static func isFileWriteError" in loot_src
    and "prefers-color-scheme:dark" in reader_src
    and "office-reader-root" in reader_src
    and "PageProgressBar" in stage_src
    and "struct HistoryNavDoor" in tabbar_src
    and "func search(" in bookmarks_src
    and "static func fit(" in bookmarks_bar_src
    and "func moveTab(" in spaces_src
    and "AsideBackgroundAudioButton" in aside_src
    and "static let toggleMute" in float_src
    and "func resend(" in agent_src
    and "overscrollBehaviorX" in swipe_src
    and "addEventListener('wheel'" not in swipe_src
    and "Open Image in Split View" in imagemenu_src
    and "static let tabRowHold: CGFloat = 40" in design_src,
    "UX Tiers 1-3 & Search ports: live downloads + file-error retry, dark/non-destructive Reader, page progress bar, nav history menus, bookmark search + overflow, recently closed in ⌘K/History, Move to Space + colours, folded audio pill, PiP scrub/mute/speed, Agent retry/edit, overscrollBehaviorX + Image split + tabRowHold",
)

# 21. Upstream follow-up features & fixes (Photos, Site Permissions, WindowFullScreen, Shared Pins, Escape, Favicon guard, Rename guard, Native PiP return, Inspector dock).
window_fs_src = read("Sources/Browse/WindowFullScreen.swift")
icons_src = read("Sources/Browse/Icons.swift")
inspector_src = read("Sources/Browse/Inspector.swift")
build_sh_src = read("build.sh")
entitlements_paths = [
    "Browse.entitlements",
    "Browse.passkeys.entitlements",
    "Browse.icloud.entitlements",
]
photos_entitled = all(
    "com.apple.security.personal-information.photos-library" in read(p)
    for p in entitlements_paths
)
check(
    "addImageToPhotos" in imagemenu_src
    and "PHAssetCreationRequest" in imagemenu_src
    and "NSPhotoLibraryAddUsageDescription" in build_sh_src
    and photos_entitled
    and "struct PermissionSites" in settings
    and "fullScreenInWindow" in settings
    and "sharedPins" in settings
    and "final class WindowFullScreen" in window_fs_src
    and "new MutationObserver" not in window_fs_src
    and "return { url: document.URL, icons: out };" in icons_src
    and "tabOriginal" in browser_src
    and "_webViewFullscreenMayReturnToInline:" in browser_src
    and "class FullScreenEscape" in app_src
    and "toggleInspectorDock" in inspector_src,
    "Upstream follow-up batch: Add Image to Photos + entitlements, Privacy PermissionSites, opt-in WindowFullScreen (0 MutationObservers), shared pins across Spaces, FullScreenEscape routing, doc-bound favicons, rename title guard, cross-Space PiP return, and dockable Web Inspector",
)

# 22. Roadmap batch & hygiene invariants (WheelGlide, User Tab Groups, Docked sidePanel, $generichide Shield, WS prewarm cleanup).
wheel_glide_src = read("Sources/Browse/WheelGlide.swift")
tab_group_src = read("Sources/Browse/TabGroup.swift")
session_src = read("Sources/Browse/Session.swift")
side_panel_src = read("Sources/Browse/ExtensionSidePanel.swift")
user_groups_lean = read("lean-proofs/Browse/UserTabGroups.lean")
agent_transport_src = read("Sources/Browse/AgentTransport.swift") if (ROOT / "Sources/Browse/AgentTransport.swift").exists() else ""
agent_all_src = agent_src + "\n" + agent_transport_src
agent_tools_src = read("Sources/Browse/AgentTools.swift")
check(
    "static var on = false" in wheel_glide_src
    and "addEventListener('wheel'" not in wheel_glide_src
    and "struct TabGroup:" in tab_group_src
    and "var groupID: UUID? = nil" in session_src
    and "var groups: [TabGroup]? = nil" in session_src
    and "namespace Browse.UserTabGroups" in user_groups_lean
    and "final class SidePanelPages" in side_panel_src
    and "struct SidePanelBeside" in side_panel_src
    and "ignore-previous-rules" in shield_src
    and "GRAFF_CODEX_WS" not in agent_all_src,
    "PR 1-4 invariants: opt-in WheelGlide, UserTabGroups + optional Session fields + Lean proof, docked SidePanel, Shield $generichide preservation, zero GRAFF_CODEX_WS workaround",
)

# 23. Out-of-the-box chat slide/live-resize balance and bounded large-page reads.
check(
    app_src.count("AgentColumn(") == 2
    and "consulting && !fullHeightAgent && !floatingAgentDrawer" not in app_src
    and "&& !floatingAgentDrawer) ? browser.prefs.agentWidth : 0" in app_src
    and "func prepareForSlide()" in stage_src
    and "slideLiveResizeWatchdog" in stage_src
    and "func prepareSlideLiveResize()" in tab_scroll_src
    and "nonisolated static func pageTextScript(" in agent_src
    and "OnceResume" in agent_src
    and "document.body ? document.body.innerText" not in agent_src
    and "Agent.pageTextScript(" in agent_tools_src
    and "document.body ? document.body.innerText" not in agent_tools_src
    and "static let longest = 16 * 1024 * 1024" in agent_transport_src
    and "if (++n >= 3) return n;" in browser_src,
    "Unified AgentColumn + balanced slide watchdog, bounded/timeout pageTextScript reads, 16 MiB AcpPipe.longest, and early-exit fillable scan",
)

# 24. macOS 26+ scrolling & WebKit performance invariants.
frames_src = read("Sources/Browse/Frames.swift")
check(
    "struct WindowChromeGlass" in design_src
    and "WindowChromeGlass(" in app_src
    and "OpaqueBackingView" in stage_src
    and "web.layer?.isOpaque = true" in tab_scroll_src
    and "final class TabStageModel" in tab_scroll_src
    and "tab.stageModel.showsLiveWeb" in stage_src
    and "'onscrollend' in window" in tab_scroll_src
    and "observer.disconnect()" in forms_src
    and "watchSettled()" in forms_src
    and "AggressiveTileRetentionEnabled" in framerate_src
    and "_WKProcessPoolConfiguration" in tab_scroll_src
    and "usesWebProcessCache" in tab_scroll_src
    and "controller.addUserScript(Scripts.veilingPicker)" not in tab_scroll_src
    and "forMainFrameOnly: true, in: Web.world" in frames_src,
    "macOS 26+ scrolling & WebKit fast path: cutout WindowChromeGlass + OpaqueBackingView, TabStageModel isolation, scrollend-only ScrollRelay, lazy FormRelay MutationObserver, AggressiveTileRetentionEnabled, shared WebProcessCache pool, lazy Veiling.picker, main-frame Frames script",
)

# 25. Real scroll-fps benchmark, BrowserOverlayState isolation, spare PageView pool, lazy StoreRelay, and consolidated main-frame scripts.
bench_swift = read("Sources/Browse/Bench.swift")
bench_cli = read("bench")
split_src = read("Sources/Browse/Split.swift")
split_drop_match = re.search(r"struct SplitDropZone: View \{.*?\n\}", split_src, re.S)
check(
    'case "scroll-fps":' in bench_swift
    and 'elif verb == "scroll-fps":' in bench_cli
    and "final class BrowserOverlayState" in browser_src
    and "struct StageFrameTracker" in split_src
    and split_drop_match is not None
    and "GeometryReader" not in split_drop_match.group(0)
    and "struct PaneTransientOverlays" in app_src
    and "static func takeWarmPage(" in tab_scroll_src
    and "Web.dropWarmPage()" in sleep_src
    and "controller.addUserScript(Scripts.storeRelay)" not in tab_scroll_src
    and "static let mainStartCore" in tab_scroll_src
    and "static let mainEndCore" in tab_scroll_src,
    "scroll-fps benchmark, @Observable BrowserOverlayState + GeometryReader-free SplitDropZone, 1-slot warm PageView pool, lazy StoreRelay, and consolidated main-frame scripts",
)

# 26. Hot-path hill-climb optimizations: TabStageModel progress/pull, debounced LauncherIndex, callback-based Tab listeners, FindState + fast findCountScript, LinkBubble idle GeometryReader guard, and O(1) shortcut/KeyLayout caching.
launcher_src = read("Sources/Browse/LauncherIndex.swift")
find_src = read("Sources/Browse/Find.swift")
keylayout_src = read("Sources/Browse/KeyLayout.swift")
bookmarks_src = read("Sources/Browse/Bookmarks.swift")
find_fn_idx = browser_src.find("func findCountScript")
idx_of_idx = browser_src.find("indexOf(q)", find_fn_idx) if find_fn_idx != -1 else -1
offset_idx = browser_src.find("offsetParent", find_fn_idx) if find_fn_idx != -1 else -1
link_bubble_match = re.search(r"struct LinkBubble: View \{.*?\n\}", status_src, re.S)
link_bubble_body = link_bubble_match.group(0) if link_bubble_match else ""
dest_if_idx = link_bubble_body.find("if let address = status.destination")
geo_idx = link_bubble_body.find("GeometryReader")
check(
    "var progress: Double = 0" in tab_scroll_src
    and "var pull: Pull? = nil" in tab_scroll_src
    and "PageProgressBar(progress: tab.progress)" not in stage_src
    and "static func scheduleBuild(" in launcher_src
    and "cachedBookmarkItems" in launcher_src
    and "tab.onAddress" in browser_src
    and "tab.onTitle" in browser_src
    and "tab.onHue" in browser_src
    and "tab.$address" not in browser_src
    and "tab.$title" not in browser_src
    and "tab.$hue" not in browser_src
    and "final class FindState" in browser_src
    and "@ObservedObject var browser: Browser" not in find_src
    and idx_of_idx != -1
    and offset_idx != -1
    and idx_of_idx < offset_idx
    and dest_if_idx != -1
    and geo_idx != -1
    and dest_if_idx < geo_idx
    and "private var byCombo" in shortcuts_src
    and "kTISNotifySelectedKeyboardInputSourceChanged" in keylayout_src
    and "func warmIndex()" in bookmarks_src,
    "Hot-path hill-climb: @Observable TabStageModel progress/pull, LauncherIndex.scheduleBuild + cachedBookmarkItems, callback Tab wiring, FindState + substring-first findCountScript, LinkBubble conditional GeometryReader, O(1) byCombo & cached KeyLayout, and Bookmarks.warmIndex",
)

# 27. ⌘S right-edge stability: StageView anchors trailing edge for left-sidebar folds and never shrinks below bounds mid-slide; Top-Tab fold keeps arcFrame stable; AsideBar syncs to panelSlide.
check(
    "pinnedSlideAnchorTrailing" in stage_src
    and "anchorTrailing: true" in app_src
    and "(browser.prefs.sidebar || browser.fullScreen)" in app_src
    and ".animation(Motion.panelSlide, value: sidebarOpen)" in aside_src,
    "⌘S right-edge stability: trailing-anchored StageView slide, stable arcFrame, and panelSlide-synced AsideBar",
)

# 28. Linear Craft + Batch A Instant Feel: zero-idle-cost keycap tooltips, CoreAnimation PulseDot, template GraffMark, cached Motion.reduced, 0ms first-frame reveal, lazy agent startup guards, @Observable OmniboxState, shape-scoped Omnibox shadows, and async Favicons.
tooltip_src = read("Sources/Browse/Tooltip.swift")
agent_cards_src = read("Sources/Browse/AgentCards.swift")
theme_src = read("Sources/Browse/Theme.swift")
fold_src = read("Sources/Browse/Fold.swift")
show_first_frame_match = re.search(r"func showFirstFrame\(\) \{.*?\n    \}", tab_src, re.S)
check(
    "final class TooltipHub" in tooltip_src
    and "struct TooltipOverlay" in tooltip_src
    and "TooltipAnchorProbe" in tooltip_src
    and ".regularExpression" not in tooltip_src
    and "func chromeTooltip(" in tooltip_src
    and "warmUntil" in tooltip_src
    and "TooltipOverlay(" in app_src
    and "agentColumnVisible" in app_src
    and "Handoff(" in app_src
    and "Motion.timingFunction" in app_src
    and ".id(tab.id)" not in re.search(r"Handoff\([^\n]+", app_src).group(0)
    and "ReduceMotionCache" in design_src
    and "static let duration: TimeInterval = 0.235" in design_src
    and "func ease(" in design_src
    and "CAAnimationGroup" in design_src
    and "isTemplate = true" in design_src
    and "CASpringAnimation" not in fold_src
    and "Motion.timingFunction" in fold_src
    and "Motion.ease(" in split_src
    and "Motion.ease(" in float_src
    and show_first_frame_match is not None
    and "0.12" not in show_first_frame_match.group(0)
    and "agentLoaded" in browser_src
    and "cachedActive" in browser_src
    and "faviconTick" in browser_src
    and "final class OmniboxState: ObservableObject" not in browser_src
    and "for session in loadedAgents" in sleep_src
    and "session.ownerPage === tab" in sleep_src
    and not re.search(r"\bagent\.", sleep_src)
    and "agentPinnedTabID" in agent_cards_src
    and "@ObservedObject private var agent: Agent" not in agent_cards_src
    and "builtIn.first" in theme_src
    and "func menuIcon(for" in icons_src
    and "loadingDisk" in icons_src
    and "lockFocus()" not in icons_src
    and "struct OmniboxFieldHost" in omnibox_src
    and "struct OmniboxList" in omnibox_src
    and "isContinuousSpellCheckingEnabled = false" in omnibox_src,
    "Linear Craft + Batch A: zero-idle-cost keycap tooltips, CoreAnimation PulseDot, template GraffMark, instant first-frame reveal, lazy agent startup guards, @Observable OmniboxState, shape-scoped Omnibox shadows, and async Favicons",
)

# 29. Root CSS custom-property guard, async TLS trust evaluation, hasCover scroll fast-path, and live pageFps in scroll-fps.
dialogs_src = read("Sources/Browse/Dialogs.swift")
check(
    "rootCustomPropertyGuard" in frames_src
    and "inherits:false" in frames_src
    and "adoptedStyleSheets" in frames_src
    and "shadowRoot" in frames_src
    and "__browse_root_var_opt" in frames_src
    and "subtree: true" not in frames_src
    and "subtree:true" not in frames_src
    and "addEventListener('scroll'" not in frames_src
    and "addEventListener('wheel'" not in frames_src
    and "Frames.rootCustomPropertyGuard" in tab_src
    and "if hasCover { onTouch?() }" in tab_src
    and "DispatchQueue.global(qos: .userInitiated).async" in dialogs_src
    and "guard loopback || excused || mainHost == host else" in dialogs_src
    and '"pageFps"' in bench_swift
    and '"pageFrameP50Ms"' in bench_swift,
    "Root custom-property isolation guard, async/main-host TLS evaluation, hasCover 120 Hz scroll guard, and WebContent pageFps reporting in scroll-fps",
)

if failures:
    print(f"\n{len(failures)} source guardrail check(s) failed.", file=sys.stderr)
    sys.exit(1)

print("\nAll static UI & changelog guardrails passed.")
