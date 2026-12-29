# Where your things go

![Passwords, bookmarks, history and sign-ins are read once from another browser's folder into browse on the same Mac. With sync on, each is sealed before it goes to CodeGraff's server, and your other Macs open it. The sync key goes from Mac to Mac as a code you type.](images/data-flow.svg)

## Bringing things over

When you bring things over from Chrome, Arc, Dia, Brave, Edge, Vivaldi or Chromium, on the welcome screens or later from the Bookmarks, History and Passwords panels, browse copies what it needs out of that browser's folder on your Mac and reads the copy. Nothing is uploaded, and the other browser isn't changed.

| What | Where it goes | How |
|---|---|---|
| Passwords | Your Mac's keychain, under browse | The other browser keeps them sealed with a key in its own keychain entry. macOS asks you once before handing browse that key. |
| Bookmarks | browse's folder on this Mac | Folders and all, with the sites' icons. |
| History | browse's folder on this Mac | Up to 10,000 places, the ones you go to most first, with how often you went, so the address field knows them. |
| Sign-ins | Each space's own website data | Each profile's cookies go into a space of its own, so you stay signed in where you were. |

From macOS 27, Chrome, Brave and Edge (and Firefox) keep their folders to themselves: macOS lets only that browser, Safari's own importer and apps with Full Disk Access read them. To bring one of them over, turn on browse under System Settings › Privacy & Security › Full Disk Access, then reopen browse. browse says so, with a button to that page, when you try. Without it, the browser's own exports still work: its bookmarks file, and its passwords CSV. Dia, Arc and Vivaldi aren't locked this way.

From Safari, use Safari's File › Export Browsing Data to File… and choose the zip it makes. Its passwords file is unencrypted, so delete the zip afterwards.

## Telegram

Telegram is off until you pair a dedicated bot. Browse contacts the Telegram Bot API directly from your Mac. It skips messages queued before setup and ignores groups, forwarded messages and other senders. After you approve a private chat, Browse sends its text and up to four prior exchanges to the selected Graff provider. Provider-hosted web search depends on your model. Telegram receives status messages and answers. The local test uses Graff without contacting Telegram.

**Full browser access** starts off. Only someone at the Mac can enable it in **Settings › Agent › Telegram**. After you confirm, anyone using the paired account can direct Graff to search, read or capture regular web pages, run scripts in them, click links and submit forms without further approval. This includes signed-in sites. Graff could read mail, send messages, change account settings or make purchases. Page content and screenshots may go to the selected model, and answers may include private details. Graff gets Browse’s MCP tools for the task. Private tabs, chat tabs, shell and file tools, and other MCP servers stay out of scope. **Try without a bot** can use the same real browser access locally.

For a Gmail summary, send `/inbox` or ask about new mail. By default, choose an open Gmail inbox on the Mac and click **Approve Once** within two minutes for each request. With full access on, Browse skips this prompt and uses the active Gmail inbox or the only eligible one. If several are open, bring the one you want to the front.

The `/inbox` shortcut sends the sender, subject, preview and time from up to ten visible unread rows to the selected Graff model. It leaves messages unopened and disables web search for this request. The summary goes to the paired chat. Browse excludes these summaries from follow-ups and prevents replay through `/last`. Other browsing requests with full access can open and act on messages.

Use `/status` to check access. In a paired chat, **Done** closes the panel, `/stop` interrupts a task and `/new` clears the conversation in Browse. All three leave access unchanged. While a task runs with full access, Browse shows **Stop** and **Turn off** over the page. **Turn off** also appears in **Settings › Agent › Telegram**. It stops the task and revokes browser access. Stopping can’t undo actions a site has already received. Switching modes clears the local conversation.

Browse keeps the bot token, pairing and up to eight recent turns in memory. Disconnecting, turning off the agent or quitting Browse clears them and ends browser access. These steps leave the messages in Telegram and any records kept by Graff or the provider. If a token is exposed, revoke it in BotFather.

## Model billing

Browse stores an explicit CodeGraff billing choice in its own access-restricted profile file, separate from sync. When you choose a different payer, Browse retires the previous model credential after any current requests finish. Until you make a choice, Browse uses your personal browser sign-in or, if absent, Graff’s configured sign-in. An interrupted or failed authorization can pause CodeGraff requests until you choose again.

## CodeGraff updates

**Update CodeGraff with browse** is off by default. When you turn it on, Browse checks GitHub for the latest stable release of the standalone `graff` command it uses in `~/.local/bin` or `~/bin`. It verifies the download checksum, Developer ID and version before replacing the command. Custom paths, links and package manager installs stay under their own update process.

Browse asks the installed CodeGraff Mac app to check for and apply its own updates. Both checks run again after each Browse update. They do not send your chats, open pages or account details.

## NanoAttention and dictation

Both options start off. When you enable **NanoAttention**, Browse asks the CodeGraff app which local models are available. When you select one and send a message, Browse creates a new CodeGraff chat titled **Browse** on this Mac. It includes your message, up to 12,000 characters of recent conversation and the page context included in the composer. That chat uses CodeGraff’s permissions, history and sync settings. Deleting a conversation in Browse leaves the CodeGraff copies in place. If the selected model becomes unavailable, Browse stops the request. Choosing a different model can send recent conversation text to that provider on your next turn.

**On-device dictation** uses CodeGraff’s installed speech model independently of the selected chat model. Clicking the microphone starts a recording of up to 105 seconds. Browse removes the temporary audio file after transcription, cancellation or an error. The words go into your draft. Sending that draft shares its text with the selected model.

## Frontend previews

When you choose **Design** or **Build a frontend**, graff receives your description and the attachments shown in the composer. The page behind the chat stays out unless you attach or pin it. The generated code stays in the conversation like other replies. If graff writes the page in its scratch folder and replies with notes, browse can save a copy of that turn’s HTML with the reply. Reopening a conversation leaves the code inactive until you open the preview.

When you pick an element with **Select**, Browse adds its CSS path and the preview width to your draft. The path can include element IDs and class names. The picker leaves out page text and form values. Graff receives the selection only when you send the edit.

Browse displays the page in a temporary WebKit view with separate website data. It blocks external resources and form submissions. The preview can run inline scripts. Files you export with **Save HTML…** run under the rules of whichever browser opens them.

## MCP tools and connected apps

The built-in browser tools run locally. Checking the tool list reads no pages.
When you add a server for graff, browse saves its URL or command and arguments
on this Mac in plain text. Leave out tokens and passwords. The server can
receive the data graff sends to its tools. A local command runs with your Mac
permissions.

[Connected apps](connected-apps.md) is off by default. An app you pair can
use the permissions you grant it, including access to pages with your
sign-ins. The initial choices include seeing tab titles and URLs and acting
in the app's own pages. Review the checkboxes before connecting. To change
access or revoke a pairing, open Settings › Agent › Connected apps.

## Sync, if you switch it on

Sync is off until you switch it on in Settings › Sync. When it's on:

- **Each thing is sealed on your Mac before it's sent.** Bookmarks, history and themes are sealed with AES-GCM. Passwords sync only behind their own switch, sealed the same way.
- **The key is yours.** It's made on your first Mac and kept in its keychain. It never goes to the server. A new Mac gets it as a sync code you type.
- **The server keeps what it can't open.** CodeGraff's server stores the sealed boxes. Even their names are keyed hashes of the addresses, not the addresses.
- **Your other Macs open them** with the same key and merge them in.
- **Delete what's synced**, in Settings › Sync, removes everything from CodeGraff's server for every Mac. Each Mac keeps its own copy.

The rest of what can leave your Mac is in the README, under [What leaves your Mac](../README.md#what-leaves-your-mac).
