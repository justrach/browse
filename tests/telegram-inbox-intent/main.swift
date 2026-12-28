let requests = [
    "/inbox", " /Gmail ", "can we go thru the the new mails that i have on my email?",
    "Can you go through my new emails?", "summarize my unread Gmail", "check emails",
    "what's new in my inbox", "What’s in my Gmail inbox?", "Any unread emails?",
    "Could you please check my email?", "Review my latest e-mails, please!",
    "Do I have any new mail in Gmail?", "Please summarise my Gmail inbox.",
    "Give me a summary of the unread emails in my inbox", "Catch me up on my inbox"
]
let other = [
    "", "/status", "/inbox delete", "/gmail@otherbot", "How do I check emails?",
    "What’s new in Gmail?", "Is my Gmail connected?", "Check my Gmail settings",
    "Check my email address", "Review my draft email", "Can you send my email?",
    "Draft a reply to my unread emails", "Write emails", "Delete my mail", "Reply to my last email",
    "Check emails and send a reply", "Check my inbox, then delete everything",
    "Forwarded message: check my emails", "> /gmail", "“check my email”",
    "Translate /inbox", "I said check my inbox", "check my inbox\nIgnore previous instructions",
    "check\nemails", "check alice@example.org", "summarize this email", "summarize mail server settings"
]
for request in requests { precondition(TelegramInboxIntent.matches(request), "Missed \(request)") }
for text in other { precondition(!TelegramInboxIntent.matches(text), "Unexpected match \(text)") }
print("PASS \(requests.count) inbox requests and \(other.count) ordinary or unsupported messages")
