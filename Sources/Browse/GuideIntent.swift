import Foundation

extension BrowseGuide {
    /// Only the user's request can suggest a guide. Keep ordinary conversation
    /// neutral, even if it mentions something a guide worked on earlier.
    static func matching(_ text: String) -> BrowseGuide? {
        let request = text.prefix(1024).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(#/^(?:(?:please|now|then|can (?:you|we)|could you|would you|help me),? )+/#, with: "")

        let goal = request.prefix(90)
        if goal.contains(#/^(?:translate|locali[sz]e|how (?:do|would) (?:i|you) say)\b/#) { return .echo }
        if goal.contains(#/^(?:summari[sz]e|recap|condense|tl;?dr|give me (?:a |the )?(?:summary|key takeaways))\b/#) { return .sage }
        if goal.contains(#/^(?:plan|schedule|map out|organize|make|build|create|put together) /#),
           goal.contains(#/\b(?:itinerary|trip|route|schedule|weekend|vacation|day|week|roadmap|agenda|timeline|plan)\b/#) {
            return .atlas
        }
        if goal.contains(#/^(?:design|redesign|mock up|build|create|make) /#),
           goal.contains(#/\b(?:landing page|website|web page|poster|dashboard|layout|interface|mockup|ui|homepage|prototype|app screen|logo)\b/#) {
            return .muse
        }
        if goal.contains(#/^(?:debug|refactor|implement|fix|explain|review|write|find|trace|troubleshoot) /#),
           goal.contains(#/\b(?:code|bug|parser|function|script|stack trace|exception|crash|sql|swift|python|javascript|typescript|compiler|regex|tests)\b/#) {
            return .patch
        }

        if goal.contains(#/^(?:write|draft|compose|edit|rewrite|polish|shorten|revise|tighten) /#) {
            let prose: Set<Substring> = [
                "email", "reply", "response", "message", "note", "letter", "post", "memo", "brief",
                "summary", "report", "proposal", "article", "paragraph", "sentence", "draft", "copy",
                "text", "caption", "invitation", "announcement", "story", "poem", "pitch"
            ]
            let object = goal.split(whereSeparator: { !$0.isLetter }).dropFirst().prefix(6)
            return object.contains(where: prose.contains) ? .pip : nil
        }
        if goal.contains(#/^(?:proofread|rephrase|reply to)\b/#) { return .pip }

        if goal.contains(#/^(?:calculate|compute|add up|total up|split the bill|split \p{Sc}?\d+)\b/#) { return .tally }
        if request.wholeMatch(of: #/show (?:me )?the difference[.?!]?/#) != nil { return .tally }
        if goal.contains(#/^(?:compare|check|show|explain|review)\b/#),
           goal.contains(#/\b(?:totals?|costs?|prices?|figures|budget|numbers|variance|rates|fees)\b/#) {
            return .tally
        }
        if goal.contains(#/^(?:search|research|look up|investigate|fact[ -]check|verify|find) /#),
           !goal.contains(#/^(?:search|find) (?:in |my |the )?(?:tabs?|bookmarks?|history|files?|bugs?)\b/#) {
            return .scout
        }
        if goal.contains(#/^(?:check|which|cite|show|give me|compare)\b/#),
           goal.contains(#/\b(?:sources?|evidence|citations?|claims?)\b/#) {
            return .scout
        }

        // A budget question often follows the figures instead of opening the turn.
        if request.contains(#/\d/#),
           request.contains(#/\b(?:how much (?:is left|remains|does each)|what does each|what(?:['’]s| is) the total)\b/#) {
            return .tally
        }
        return nil
    }
}
