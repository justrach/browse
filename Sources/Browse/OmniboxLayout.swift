import Foundation

/// The web view extends behind the floating chat. Its address field should
/// use only the visible part of the active pane, even during a split drag.
struct OmniboxLayout {
    static let minimum: CGFloat = 260
    let leading: CGFloat
    let trailing: CGFloat
    let width: CGFloat

    init(window: CGFloat, sidebar: CGFloat, docked: CGFloat, drawer: CGFloat,
         split: (leading: CGFloat, trailing: CGFloat)) {
        // Leave room for a compact address, the search icon and the gutters.
        let minimum = Self.minimum
        let right = max(docked + split.trailing, drawer)
        let left = sidebar + split.leading
        if window - left - right >= minimum {
            leading = left
            trailing = right
        } else if window - sidebar - max(docked, drawer) >= minimum {
            // A sliver of a split is too small. Use the visible page instead.
            leading = sidebar
            trailing = max(docked, drawer)
        } else {
            // There is no usable space beside the drawer. Keep the command
            // bar reachable over the stage, even at the minimum window size.
            leading = min(sidebar, max(0, window - minimum))
            trailing = 0
        }
        width = max(0, window - leading - trailing)
    }
}
