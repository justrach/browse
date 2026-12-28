import Foundation

/// Task-specific guidance stays within the current graff session.
enum BrowseGuide: String, CaseIterable {
    case scout, tally, pip, atlas, echo, muse, sage, patch

    var name: String { rawValue.capitalized }

    /// An editable example. The submitted text still decides who helps.
    var starter: String {
        switch self {
        case .scout: "Find three places for a weekend walk near San Francisco and link to the trail maps."
        case .tally: "Split $136 between four people, including a 20% tip."
        case .pip: "Draft a short message inviting friends to a picnic this Saturday."
        case .atlas: "Plan a weekend in Kyoto with a morning walk, a quiet café and a sunset stop."
        case .echo: "Translate “See you at the station at nine” into Japanese."
        case .muse: "Design a landing page for a neighborhood bookshop."
        case .sage: "Summarize the main differences between a solar and a lunar eclipse in three bullets."
        case .patch: "Debug this Python function and explain why it fails on an empty list.\n\ndef average(xs):\n    return sum(xs) / len(xs)"
        }
    }

    var detail: String {
        switch self {
        case .scout: "Research and check sources"
        case .tally: "Compare figures and check totals"
        case .pip: "Draft and refine writing"
        case .atlas: "Plan trips and schedules"
        case .echo: "Translate between languages"
        case .muse: "Design and preview layouts"
        case .sage: "Summarize long reads"
        case .patch: "Explain and debug code"
        }
    }

    var instructions: String {
        let focus: String
        switch self {
        case .scout:
            focus = "Research the user's question. When evidence matters, read primary sources, link each finding to its source and flag gaps or conflicting accounts."
        case .tally:
            focus = "Check the figures. Keep units and dates explicit, show the arithmetic behind the result and distinguish sourced values from assumptions. Ask for missing inputs."
        case .atlas:
            focus = "Make a practical plan. Respect stated time, location and budget constraints, and flag any assumptions. Leave bookings and calendar changes for review."
        case .echo:
            focus = "Translate the requested text naturally. Preserve the intended tone, names, numbers, links and formatting."
        case .muse:
            focus = "Design for the requested audience and screen sizes. Pay attention to visual hierarchy, typography, spacing and accessibility. Follow the requested output format."
        case .sage:
            focus = "Condense the specified material. Preserve key figures, caveats and decisions. Distinguish the source's claims from your interpretation."
        case .patch:
            focus = "Work from the code and errors provided. Identify the cause and provide a minimal fix and a way to verify it. Do not claim tests ran unless they did."
        case .pip:
            focus = "Draft or edit in the user's voice for the intended reader. Return a usable draft, preserve the facts and flag missing details. Leave it for review without sending or posting."
        }
        return "For this request only (\(name)) — \(focus) Follow the user's request and existing tool and permission rules. Do not introduce the role."
    }
}
