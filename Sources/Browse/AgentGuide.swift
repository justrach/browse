import SwiftUI

/// The two places to work, and the controls that matter once work starts.
struct AgentGuide: View {
    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            Text("Get started with graff")
                .font(.system(size: 17, weight: .semibold))
            Text("Press ⌘; to toggle the agent sidebar beside any page, ⇧⌘; to expand full screen, or . while reading to ask right away.")
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            step("doc.text", "Choose the context", "Press . while reading. The page title and domain above the input show what will be included. Use × to exclude it, + to include it, or the pin to keep that page attached as you change tabs.")
            step("text.quote", "Ask about a passage", "Enable “Ask about selected text” in Settings › Agent. Right-click a passage and review the preview. Remove the page context to send just the excerpt. Click its source in a draft or chat to find it on the page.")
            step("arrow.up.right.square", "Follow the activity", "Open Sources on a reply to revisit a page, or expand the activity row for the full sequence of steps. Agent pages shows the pages graff still has open.")
            step("bubble.left.and.bubble.right", "Follow the thread", "Ask a follow-up, or type while it works to queue a message. Stop pauses queued messages too.")
            step("puzzlepiece.extension", "Choose tools", "Browse supplies browser tools automatically. Open Conversation options › MCP tools to check them, add servers to graff or let another app use Browse.")
            step("square.stack", "Use a task again", "Type $ to insert instructions into a draft. Turn on Task library in Settings › Agent and save instructions from the chat menu. You can also choose a saved task when you select text on a page. Review the draft before sending.")
            step("rectangle.on.rectangle", "Keep your place", "Click Shared in the sidebar and choose Separate per tab to return to each chat and draft as you browse. Pin a page to keep that chat in view. When a task is running, use Return to tab to continue it. Sent chats stay in history. Unsent drafts last until the tab closes or Browse quits.")
            Divider()
            step("arrow.up.left.and.arrow.down.right", "Room for a bigger task", "Expand the conversation for research across sources. The side column includes the page in front. The expanded view leaves it out. Pinned pages stay attached in either view.")
            Text("graff can use browser tools and work on your Mac. Say what result you want and what it should leave for your review; a task prompt is guidance, not a permission setting.")
                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Text("Interrupted work offers Reconnect. Continue prepares a follow-up for you to send. Conversation options has Report a problem; you can also type /feedback followed by a description.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
          }
          .foregroundStyle(Palette.ink)
          .padding(22)
        }
        .frame(width: 350, height: 540)
        .background(Palette.ground)
    }

    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(Palette.muted)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
