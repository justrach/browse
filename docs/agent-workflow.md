# Research with graff

## Start with an example

Turn on **Settings › Agent › Automatic agents** with a graff model selected. Open a new tab, a new chat or an empty task sidebar to see the eight agents. Hover over one to see what it does. Click to prepare a draft, edit it and press Return when ready. You can also type your own request directly. Browse chooses the agent from the text you send.

## Run two tasks at once

Choose **New chat tab** from the task title menu and start a second task while the first runs. Click either tab to see its progress. **Stop** affects only that conversation. A follow-up in the same conversation waits for its turn. For independent sidebars on web pages, turn on **Settings › Agent › Keep a conversation per tab**.

## Beside a page

Press **⌘;** to open chat beside a page. With tabs across the top, the left sidebar button moves your tabs and the right one opens or closes chat. Press **.** while reading to focus the chat. Periods in forms and text fields still work as punctuation.

The card in the reply box shows the page title and domain. Click it to pin that page while switching tabs. Click the pinned card again to follow the current tab. Hover over the card and click **×** to exclude the page. Click **Page excluded** to include it again.

Turn on **Settings › Agent › Ask about selected text** to add **Ask graff about Selection** to the page's context menu. It prepares a draft with a removable selected-text preview and source link. Review or expand the preview, change the question, then send. Existing draft words are preserved. Password selections are excluded. Excerpts keep their original text and source when you switch tabs, navigate the source or queue a follow-up. Exclude the page context to send only the excerpt.

Choose **+ › Suggested tasks** to start with an editable draft. When comparing tabs, name the criteria you care about. Try “Compare these proposals on cost, evidence, and implementation effort.”

Read the answer and open its source cards as tabs. **Activity** shows recent reported actions while the agent works, retaining every running tool and opening its task list. Choose **Details** for all actions; choose a tool's **Result** for output or a diff. Checkmarks mean completed actions, spinners mean running actions, and red marks mean failures. Before any action is reported, the view says it is preparing the next step; it does not invent progress.

## Across sources

Open the task title menu and choose **Expand full view** for a longer conversation. The expanded composer sends your words without automatically attaching the current page. Choose **Attach current page** to pin it; a pinned page stays attached in either layout. Selected-text attachments also stay with the draft. Choose **Recent conversations** from the task title menu to resume a chat. Switching layouts keeps your draft.

When graff needs your input, **Answer** focuses the reply box. Approval buttons stay with the request. **Continue** prepares a follow-up without sending it. A failed turn offers **Reconnect**. After a completed answer, type directly in the reply box.

Expand **Agent pages** to see pages graff currently has open. Choose a row to open a copy in your tabs, with the browser's sign-ins. Updates to this list never switch tabs or take keyboard focus. Sources that were only read and immediately closed remain in the activity and source links instead. Switching chat tabs shows the selected conversation’s agent pages. Return to a running tab to follow its progress.

While a run is working, sending a follow-up adds it to the queue. **Stop** pauses that queue. Sending another message or choosing **Send now** is a deliberate continuation.

## Recovering and reporting

If a run is unresponsive, open **Conversation options → Reconnect**. Reconnecting ends the old process, restores the saved session, and holds queued messages. If the session is unavailable, browse supplies the visible transcript before the next prompt. Actions already performed are not undone, and the old task is not automatically repeated.

Use the flag beneath an answer, **Conversation options → Report an agent problem**, or `/feedback` followed by a description. Choose the problem type, describe what happened and what you expected, then copy the report or review a GitHub draft. The draft contains the description and build details; it does not collect the chat or page. Submission happens on GitHub.

## A feedback-to-fix workflow

The reporting entry point is implemented. Automatic repair is a separate next stage: reproduce a submitted report in an isolated bench world, determine whether browse or graff owns the cause, fix it on a branch, run the relevant checks, and prepare a pull request for review. Graff reports and upstream fixes follow this repository's codegraff issue policy.

## Validation

After `./build.sh debug`, run `python3 tests/agent-recovery.py`. It starts a hidden, separate test world with a scripted ACP agent and runs 14 checks covering keyboard focus, period-shortcut routing and punctuation protection, recovery, queue ordering, local feedback routing, selected-text review and source identity, password exclusion, pinned and excluded context, task states, and agent-page navigation. It sends no prompts to a real model.
