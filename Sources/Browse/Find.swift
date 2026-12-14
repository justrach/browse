import AppKit
import SwiftUI

/// Looking for a word on the page: frosted floating pill in the top-right
/// corner with live match counter (`3 / 12`), `Return` / `⇧Return` stepping,
/// and instant clear/dismiss.
struct FindBar: View {
    let browser: Browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var clearFocusTick = 0
    private enum Arrangement { case inline, stacked, narrow }
    @State private var arrangement = Arrangement.inline

    var body: some View {
        let find = browser.findState
        let dark = scheme == .dark
        let stacked = arrangement != .inline
        let narrow = arrangement == .narrow
        let shape = RoundedRectangle(cornerRadius: stacked ? 14 : 19, style: .continuous)
        let border = contrast == .increased ? Palette.muted : Palette.ink.opacity(dark ? 0.18 : 0.12)
        // Switching layouts keeps the field and its selection alive while the
        // split divider moves. In the smallest pane the count gets its own row.
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
        let controls = narrow ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(find.missed ? Palette.unsafe : Palette.muted)
                    .accessibilityHidden(true)
                FindField(
                    text: Binding(get: { find.needle }, set: { browser.needle = $0 }),
                    focusTick: find.focus &+ clearFocusTick,
                    onSubmit: { forward in browser.look(forward: forward) },
                    onClose: { browser.closeFind() }
                )
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: 18)
                if !find.needle.isEmpty {
                    StepButton(icon: "xmark.circle.fill", label: "Clear search") {
                        browser.needle = ""
                        clearFocusTick &+= 1
                    }
                }
            }
            .frame(height: 24)

            controls {
                if !find.needle.isEmpty {
                    matchCount(find)
                }
                if arrangement == .stacked {
                    Spacer(minLength: 0)
                } else if !stacked {
                    Rectangle()
                        .fill(Palette.hairline)
                        .frame(width: 1, height: 14)
                        .padding(.horizontal, 2)
                }
                HStack(spacing: narrow ? 1 : 4) {
                    let cantStep = find.needle.isEmpty || find.missed
                    StepButton(icon: "chevron.up", label: "Previous match", shortcut: "⇧↩", disabled: cantStep) {
                        browser.look(forward: false)
                    }
                    StepButton(icon: "chevron.down", label: "Next match", shortcut: "↩", disabled: cantStep) {
                        browser.look(forward: true)
                    }
                    StepButton(icon: "xmark", label: "Close Find", shortcut: "esc") {
                        browser.closeFind()
                    }
                }
            }
        }
        .padding(.leading, stacked ? 0 : 5)
        .padding(.horizontal, narrow ? 4 : 7)
        .padding(.vertical, 6)
        .frame(minWidth: 0, maxWidth: 360)
        .onGeometryChange(for: Arrangement.self) { geometry in
            let width = geometry.size.width
            if width < 180 { return .narrow }
            return width < 284 ? .stacked : .inline
        } action: { arrangement = $0 }
        .background(Palette.ground.opacity(dark ? 0.84 : 0.90), in: shape)
        .background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(find.missed ? Palette.unsafe : border, lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.34 : 0.12), radius: 20, y: 6)
        .padding(.top, 12)
        .padding(.horizontal, 10)
        .animation(Motion.quick, value: find.missed)
    }

    @ViewBuilder
    private func matchCount(_ find: FindState) -> some View {
        if find.missed || find.matches > 0 {
            let index = max(1, find.index)
            let total = find.matches >= 1000 ? "999+" : "\(find.matches)"
            let spokenTotal = find.matches >= 1000 ? "at least 1000" : total
            Text(find.missed ? "No matches" : "\(index) / \(total)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(find.missed ? Palette.unsafe : Palette.ink)
                .lineLimit(1)
                .accessibilityLabel(find.missed ? "No matches" : "Match \(index) of \(spokenTotal)")
        }
    }

    private struct FindField: NSViewRepresentable {
        @Binding var text: String
        let focusTick: Int
        let onSubmit: (Bool) -> Void
        let onClose: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

        func makeNSView(context: Context) -> NSTextField {
            let field = NSTextField()
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = .systemFont(ofSize: 12.5)
            field.textColor = Palette.NS.ink
            field.setAccessibilityLabel("Find on page")
            field.placeholderAttributedString = NSAttributedString(
                string: "Find on page",
                attributes: [.foregroundColor: Palette.NS.muted]
            )
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.lineBreakMode = .byTruncatingTail
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.delegate = context.coordinator
            field.stringValue = text
            return field
        }

        func updateNSView(_ field: NSTextField, context: Context) {
            context.coordinator.parent = self
            if field.stringValue != text {
                field.stringValue = text
            }
            context.coordinator.focusIfNeeded(field)
        }

        @MainActor
        final class Coordinator: NSObject, NSTextFieldDelegate {
            var parent: FindField
            private var didInitialFocus = false
            private var lastFocusTick: Int

            init(parent: FindField) {
                self.parent = parent
                self.lastFocusTick = parent.focusTick
            }

            func focusIfNeeded(_ field: NSTextField) {
                guard !didInitialFocus || lastFocusTick != parent.focusTick else { return }
                didInitialFocus = true
                lastFocusTick = parent.focusTick
                DispatchQueue.main.async { [weak field] in
                    guard let field, let window = field.window else { return }
                    window.makeFirstResponder(field)
                    (field.currentEditor() as? NSTextView)?.selectAll(nil)
                }
            }

            func controlTextDidChange(_ obj: Notification) {
                guard let field = obj.object as? NSTextField else { return }
                if parent.text != field.stringValue {
                    parent.text = field.stringValue
                }
            }

            func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
                if selector == #selector(NSResponder.insertNewline(_:)) {
                    let forward = !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
                    parent.onSubmit(forward)
                    return true
                }
                if selector == #selector(NSResponder.cancelOperation(_:)) {
                    parent.onClose()
                    return true
                }
                return false
            }
        }
    }

    private struct StepButton: View {
        let icon: String
        let label: String
        var shortcut: String? = nil
        var disabled: Bool = false
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(disabled ? Palette.faint : (hovering ? Palette.ink : Palette.muted))
                    .frame(width: 24, height: 24)
                    .background(hovering && !disabled ? Palette.hover : .clear, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel(label)
            .help(shortcut.map { "\(label)   \($0)" } ?? label)
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
        }
    }
}
