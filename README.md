<p align="center">
  <img src="Icon/browse.png" alt="browse" width="96" height="96">
</p>

<h1 align="center">browse</h1>

<p align="center">
  More room for the web.<br>
  A small browser for the Mac, with <a href="https://github.com/justrach/codegraff">graff</a> close by when you want a hand.
</p>

<p align="center">
  <strong><a href="https://github.com/justrach/browse/releases/latest">Download for Mac</a></strong> · macOS 14 or later · free
</p>

![browse showing a Wikipedia article, with nothing around the page but a row of tabs](docs/screenshots/browse.png)

<p align="center"><a href="https://github.com/justrach/browse/raw/refs/heads/main/docs/videos/browse-demo.mp4">Watch the demo →</a></p>

## The page first

The tabs and the page are the whole window. **⌘L** to go somewhere, **⌘K** to find a tab, **⌘S** to hide the tabs altogether. **⌘D** opens a fresh tab on the right with the address field ready for typing. Drag an existing tab onto either side to use that page. Press **⌘D** again to leave Split View.

- WebKit, the engine already in your Mac: a 9 MB app, and [about half Chrome's memory](docs/performance.md).
- Ads and trackers blocked before pages load. Idle tabs sleep.
- Passwords in your Mac's keychain. Chrome extensions on macOS 15.4 or later.
- Bookmarks, history and passwords come over from Chrome, Arc, Brave, Edge, Firefox and others in one step.

## graff, beside the page

Open graff with **⌘;**, or press **.** while reading to ask beside the page. You can also type a question in the address field and press **⌘↩**. graff can fill in a form for you to check. It doesn't submit, pay or send anything unless you ask.

![graff's column beside a form](docs/screenshots/column-rounded-light.png)

Browse runs the [graff command](https://github.com/justrach/codegraff) on this Mac. Use your provider sign-in in Graff or choose a CodeGraff model. You can switch the agent off in Settings › Agent.

For CodeGraff models, open **Settings › Agent › Model billing › Choose account**. Sign in with your invited email, select Personal or an eligible organization and approve Browse. If you hit a spending limit, use **Billing** in the chat to switch accounts, then click **Retry**. Current work finishes with its original payer. The next message, including one already queued, uses the new choice. Your browser sync account stays separate.

To keep both installs current, enable **Settings › About › Update CodeGraff with browse**. Browse checks the installed Mac app and standalone `graff` command when you enable it and with each new Browse build. **Update now** runs the same check on demand. Running chats stay open. Restart CodeGraff when convenient to use an updated app.

Open **… › MCP tools** in the sidebar to check the built-in browser tools or add a server to graff. Choose **CodeGraff** to pair directly on this Mac. See [Connected apps](docs/connected-apps.md) for setup and permissions for CodeGraff, Codex, Claude Code and other MCP clients.

### Ask from Telegram

Open **Settings › Agent › Telegram › Set up** or choose **Telegram** in the chat menu. **Try without a bot** runs a real prompt with your Graff account while keeping Telegram disconnected.

1. Send `/newbot` to [@BotFather](https://t.me/BotFather) and create a bot exclusively for Browse. Paste its token only into the **Bot token** field in Browse.
2. Click **Connect**, then scan the QR or open the link and tap **Start** in Telegram. Approve your own account on the Mac.
3. Keep Browse running and your Mac awake. Send a question to the bot, then follow up. Use `/status`, `/stop`, `/last` or `/new` to check progress, interrupt, repeat the last answer or start fresh.

By default, Graff can’t see your tabs. To summarize email, open Gmail in a regular Browse tab, send `/inbox` and click **Approve Once** on the Mac. Browse shares up to ten visible unread previews with your selected model and leaves the messages unread.

To let Graff use your browser, open **Settings › Agent › Telegram › Open…** on the Mac after pairing. Turn on **Full browser access**, read the warning and choose **Allow for This Connection**. You can also try the switch in **Try without a bot**.

> **Warning**
>
> Anyone using the paired account can ask Graff to search, read signed-in pages, send messages or make purchases without another prompt. This also skips the Mac prompt for `/inbox`. Page content can reach your model and replies go to the paired chat.

Send `/status` to check access. **Done** closes the panel and keeps the connection active. Like `/stop` and `/new`, it leaves browser access unchanged. Click **Turn off** in **Settings › Agent › Telegram** to stop the current task and revoke access. Switching modes clears the conversation on the Mac.

Telegram uses a separate conversation with your selected Graff model. Your plan or credits apply. Disconnecting or quitting clears the pairing and browser access. [How Telegram messages are handled](docs/your-data.md#telegram).

### Local models and dictation

On Apple silicon, [download the CodeGraff Mac app](https://github.com/justrach/nanoharness/releases/latest/download/CodeGraff-macos-arm64.dmg). Browse uses the app’s NanoAttention runtime and downloads. In **Settings › Agent**, turn on either feature independently.

- **NanoAttention**. In CodeGraff, open **Settings › Agents › NanoAttention**, download a supported model and start it. Keep CodeGraff open. In Browse, choose **NanoAttention** in the model picker. Each message creates a CodeGraff chat using the selected local model. CodeGraff’s permissions and sync settings apply. This route accepts text and page excerpts. If the model stops, Browse asks you to restart it.
- **On-device dictation**. Download a speech model in CodeGraff’s dictation settings. Click the mic in Ask or chat, speak, then press Return or click Stop. Review the draft before sending. Escape discards the recording. Dictation works with any chat model.

### Return to a project

Click a chat title or right-click a conversation and choose **Move to Project › New Project**. Give the project a name, then use **All projects** in the sidebar to filter your conversations. A branch stays in the same project. Projects group chats locally and don't add anything to a prompt.

Choose **Mark as Unread** to leave yourself a reminder. Opening the conversation clears its dot. **Archive Chat** takes a conversation out of recent chats. Find it under **Archived**, where you can still search and read it. Choose **Restore to Chats** or send a follow-up to bring it back.

### Reuse a prompt

On a new tab, open **Work** to compare contract renewals, review a budget or shortlist vendors. You can also type `$law`, `$finance` or `$vendor` in a chat and choose the suggestion. Review the draft and attach the documents you want to compare before sending.

To keep your own prompts, enable **Settings › Agent › Task library**. Hover over a question you sent, click its bookmark, then review the name and text. The task saves only the words. Type `$` to insert a saved task in another chat.

### Schedule a recurring brief

Enable **Settings › Agent › Task library**, then open **Tasks › Task library** on a new tab. Save a prompt and click **Schedule** on its card. Review the text and choose daily, weekdays or a day of the week. Click the next run time to change or stop it. Editing the saved instructions clears the schedule.

Browse runs one brief at a time while open with Agent and Task library enabled. A missed schedule runs once when Browse next has a chance. Find the result in **Unread** under **Scheduled briefs**. Failed runs appear there too.

Each run passes the saved text as a command-line argument to a fresh graff process using its default model. Keep secrets out of the text. Usage may cost credits. Provider-hosted search depends on your model. The run has no access to open tabs, attachments or local tools.

### Open a saved preview

In a full-page chat, the latest interactive HTML page from graff appears in the reply. Use it there or click the arrows at the top right to expand it. Press Escape to return with your selections intact. Earlier versions and sidebar chats have an **Open preview** button. Saved previews need the original file on this Mac.

The preview runs locally with external resources blocked. Click a web link and check the address before choosing **Open link**.

### Build a frontend

For an inline preview, enable **Settings › Agent › Frontend previews**, press Tab on a new tab, describe the page and select **Design** before sending. Design applies to one message. You can then chat normally or choose **Design** again to revise the page. Expand the result to try it at a larger size, or choose **Edit** to work beside the chat. A saved conversation waits for you to choose **Show visual** before running the page.

For the side-by-side workspace, choose **Build a frontend**, or open it from graff’s **…** menu in an existing chat. Describe the page you want and send it. Try “Build a ceramics studio landing page with a workshop picker.” You can attach a reference image.

Try the page beside graff, switch to phone width or inspect the HTML. Ask for a change in the same conversation. The last complete page stays visible until the next one is ready. Reopen **Build a frontend** in that chat to see it again.

To change one part, choose **Select** and click it in the preview. The outline shows what you picked. Use the up arrow above the draft to move from an icon to its button or a larger section. Describe the change and press **Send**. Press **Esc** to cancel picking, or **×** beside the selection to remove it and keep your draft.

The preview runs a single HTML file with inline CSS and JavaScript in a separate, temporary WebKit view. Use inline images and sample data. External resources and form submissions are blocked. **Save HTML…** writes the page to a file you choose. Review the code before running it elsewhere, where those restrictions no longer apply.

## What leaves your Mac

Only what you ask for. A question, and the page you ask about, go to CodeGraff. Google's suggestions, if you turn them on, see what you type in the address field. Sync, if you turn it on, sends your things sealed with a key only your Macs have. [Where your things go](docs/your-data.md) has the details.

## Build it

macOS 14 or later and Xcode 16.

```sh
./build.sh            # build/browse.app, signed for this Mac
open build/browse.app
```

[CONTRIBUTING.md](CONTRIBUTING.md) is where to start. The [changelog](CHANGELOG.md) says what's new.

## License

[AGPL-3.0](LICENSE). browse began as a fork of [Search](https://github.com/driceroland/Search) by Office Commun; the code it inherited keeps its original [MIT notice](docs/legal/upstream-mit.txt), which doesn't extend to new browse work. The Jev step code adapts Browser Use's jev-ultrafast (MIT).
