import Foundation

enum TelegramInboxIntent {
    /// Only a complete request can prompt for approval. A quoted command,
    /// pasted thread or second instruction stays in the regular text chat.
    static func matches(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard line.count <= 200, !line.contains(where: \.isNewline) else { return false }
        if line == "/inbox" || line == "/gmail" { return true }

        let request = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(#/^(?:(?:please|hey|(?:can|could|would) (?:you|we)),? )+/#, with: "")
            .replacing(#/(?:,? please)?[.?!]*$/#, with: "")

        if request.wholeMatch(of: #/what(?:['’]s| is) (?:new |unread )?in (?:my (?:gmail|email|inbox|gmail inbox)|the inbox)/#) != nil {
            return true
        }
        if request.wholeMatch(of: #/(?:do i have |are there )?any (?:new |unread )?(?:mails?|emails?)(?: in (?:my )?(?:gmail|inbox))?/#) != nil {
            return true
        }

        let target = request.replacing(#/^(?:check|read|review|summari[sz]e|recap|go (?:through|thru)|look (?:through|at)|catch me up on|give me a summary of|show me) /#, with: "")
        guard target != request else { return false }
        let mailbox = target
            .replacing(#/^(?:all )?(?:my |the (?:the )?)?(?:new |recent |latest |unread ){0,2}/#, with: "")
            .replacing(#/(?: that i have)? (?:in|on) (?:my )?(?:email|gmail|inbox)$/#, with: "")
        return mailbox.wholeMatch(of: #/(?:gmail(?: inbox)?|inbox|mails?|e-?mails?)/#) != nil
    }
}
