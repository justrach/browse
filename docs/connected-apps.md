# Connected apps

## Use tools in Browse

Open the task title menu in the sidebar and choose **MCP tools › Browser tools**. Browse
checks its local server and lists the available tools by task. Expand a
group or press **⌘F** to search by action, description or tool name. You can
select the exact name to copy it. **Check again** refreshes the list without
reading any pages. This works with **Allow connected apps** off.

To give graff more tools, choose **Servers**. Use a trusted HTTPS URL,
a local HTTP endpoint, or a local executable with one argument per line.
The **Figma Desktop** preset fills in the local address. Enable the MCP server
in Figma Desktop first. Browse saves these settings on this Mac in plain text.
Keep secrets out of URLs and arguments. For servers with custom headers or
sign-in, use an existing graff configuration. **Use all configured servers**
lets graff import all its configured servers, including local commands.

Enable only the servers you want. Start a new chat or reconnect the current
one to apply changes. The current chat keeps its tools until then. Only the
graff backend receives the individual entries over ACP. The browser check
doesn't run those commands or test a third-party service.

## Use Browse from another app

Open **… › MCP tools** in the sidebar and choose an app under **Connected
apps**. Turn on connected apps and keep Browse running. Each new pairing
needs your approval.

### CodeGraff

1. Select **Open CodeGraff**. Select this Mac in CodeGraff and go to
   **Settings › Accounts › browse › Connect**.
2. Check that both apps show the same six digits. In Browse, review the
   permissions and click **Connect** if you started the request.
3. Start a new run in CodeGraff and ask it to open a page in Browse.

CodeGraff pairs directly with its own key. You can also start here from
**Settings › Agent › Connected apps › Set up…** in Browse before your first
pairing. The built-in agent works with connected apps turned off.

### Codex, Claude Code and other MCP clients

1. For Codex or Claude Code, select **Copy command** and run it in Terminal.
   For other clients, choose **Other apps › Copy JSON** and add the Browse
   entry to the client’s MCP configuration. Use a distinct name per client.
2. Start the client and compare the six-digit codes. If the client hides its
   code, choose **Pair again or show the code in Terminal** and run the copied
   pairing command with the same name.
3. Approve only a matching request you started. Review the permissions and
   click **Connect** in Browse.

### Manage access

The default permissions allow an app to see tab titles and addresses and
act in its own pages using your sign-ins. Acting in existing tabs and
running scripts are separate permissions. A checkmark beside an app means
Browse has a saved pairing with that name. It does not indicate a live session.

If discovery fails, look for **Retry** in Browse, then reconnect the client.
Copy a fresh command if you move Browse. Turning the switch off blocks paired
apps and closes their hidden pages. Select an app to change its permissions
or revoke access. **App access** lists every pairing, including other clients.

## Connection protocol

Another app on the Mac, the CodeGraff app first, can use browse as its browser for
agent web tasks: the same tools graff has (`search`, `read_pages`, `open`,
`fill`, `drive`…), with the user's own sign-ins, limited to what the user
allowed, every request signed. The user switches it on in
Settings › Agent › Connected apps; it's off by default. The code is
`Sources/Browse/Connect.swift`, and `tools/connect-client.swift` is a
complete client to copy from (`swift tools/connect-client.swift check` runs
the refusals below against a running browse).

Protocol `v1-p256-sig`.

## Finding browse

While Connected apps is on and browse is running,
`~/Library/Application Support/browse/Agent/connect.json` (mode 0600) says
where it is:

```json
{"protocol": ["v1-p256-sig"], "port": 57232, "browse_key": "<base64>", "pid": 64650}
```

It holds no secret. The server is on `127.0.0.1:<port>` only.

## Encodings

- Keys: P-256, base64 (standard, padded) of the X9.63 uncompressed point,
  65 bytes (`SecKeyCopyExternalRepresentation`, CryptoKit `x963Representation`).
- Signatures: base64 of ASN.1 DER ECDSA over SHA-256 of the UTF-8 string
  (`SecKeyCreateSignature` with `.ecdsaSignatureMessageX962SHA256`, CryptoKit
  `derRepresentation`).
- Nonces: 16 random bytes, 32 lowercase hex characters.
- Timestamps: unix milliseconds, decimal.

## Pairing

1. `POST /pair`, unsigned:
   `{"client_key": "<b64>", "name": "CodeGraff", "nonce": "<hex>", "protocol": ["v1-p256-sig"]}`
   → `200 {"protocol": "v1-p256-sig", "client_id": "<uuid>", "browse_key": "<b64>", "expires_in": 120}`.
   Errors: `403 connected_apps_off`, `409 pairing_in_progress`, `400 bad_request`.
2. Both apps show the code: the first 4 bytes of
   SHA-256(browse_key ‖ client_key ‖ nonce), raw bytes (65 + 65 + 16), read as
   a big-endian UInt32, mod 1,000,000, as 6 digits. The user checks they
   match, and picks scopes in browse.
3. `POST /pair/status`, signed with the new client_id, body `{}` →
   `{"status": "pending" | "paired" | "declined" | "expired", "scopes": [...]}`.

## Every request

`POST /mcp` with an MCP JSON-RPC message. The answer is always one
`application/json` body, never a stream, and there's no MCP session to carry.
Headers:

| Header | |
| --- | --- |
| `X-Client-Id` | from pairing |
| `X-Timestamp` | within 60 s of browse's clock |
| `X-Nonce` | never reused within 120 s |
| `X-Signature` | over `METHOD\|path\|sha256hex(body)\|timestamp\|nonce\|client_id` |

`path` is the request target as sent (`/mcp`); `sha256hex` is lowercase hex
of the raw body bytes. Refused with `401` and `unknown_client`,
`bad_signature`, `stale` or `replayed`. A request with any `Origin`, or a
`Host` other than `127.0.0.1:<port>`, is refused with `403 bad_origin`.

Every answer to a signed request carries `X-Signature`, by `browse_key`, over
`sha256hex(response body)|request nonce`. A notification's `202` has an
empty body, signed the same way.

### Sessions

An app running several agents keeps them apart with
`params._meta["browse/session"]` on `tools/call` (up to 64 of
`[A-Za-z0-9._:-]`). A session sees and closes only its own pages. Without
one, calls share the app's own pool. `POST /session/close`
`{"session": "<id>"}`, signed, closes a session's pages → `{"closed": n}`.

## Scopes

| Scope | Tools | Default |
| --- | --- | --- |
| `read` | `search`, `read_pages`, `tabs` (titles and addresses), `read`, `read_markdown`, `page_info`, `links`, `snapshot` on the app's own pages | on |
| `act-own-pages` | `open`, `open_tab` (requires `act-user-tabs`), `go`, `back`, `forward`, `reload`, `form_fields`, `fill`, `click`, `click_at`, `type`, `submit`, `drive`, `screenshot`, `scroll`, `press_key`, `hover`, `wait_for`, `close`, `show`, on pages opened for the app | on |
| `act-user-tabs` | the same, plus `open_tab` and `read`/`read_markdown`/`page_info`/`links`/`snapshot`, in the user's own tabs; browse asks the user once each time it opens | off |
| `run-js` | `run_js` in the app's own pages (and the user's tabs with `act-user-tabs`) | off |

`tools/list` shows only what the app may use. A call outside its scopes, or
to a tool no app may use (`theme`), is refused with
`403 {"error": "out_of_scope", "tool", "scope"}`; the user saying no to their
tabs, with `403 {"error": "declined"}`. For every app, browse never types
into a password field, redacts secret fields in `snapshot` and `screenshot`,
and `drive` stops before paying, sending, posting, booking, deleting or
signing up.

## Stdio MCP bridge (`browse-mcp`)

For coding agents that speak MCP over stdio (Antigravity, Claude Code, Codex,
Cursor, etc.), `browse.app/Contents/MacOS/browse-mcp` is built on
`modelcontextprotocol/swift-sdk`, speaks `v1-p256-sig` automatically, publishes
MCP `Tool.Annotations`, and exposes MCP resources (`browse://tabs`,
`browse://active`).

Select **Claude Code** or **Codex** and run the copied command in Terminal.
For other clients, **Other apps** gives you a JSON entry for their MCP settings.
Use a distinct `--name` for each client and the same name with `--pair-only`.
For example, a client named Antigravity can use this configuration.

```json
{
  "mcpServers": {
    "browse": {
      "command": "/Applications/browse.app/Contents/MacOS/browse-mcp",
      "args": ["--name", "Antigravity"]
    }
  }
}
```

On first discovery or use, `browse-mcp` pairs once with a 6-digit confirmation in
`browse`'s window (enable **Read and act in your tabs** there if you want the
agent to inspect or screenshot your open tabs with `page: "active"`).

## Visibility and revocation

A pill over the page names the app while it's driving, with its page count.
**MCP tools › App access** lists each app and when it was last used.
Expand a row to change permissions or revoke access. An app unused for 30 days is
forgotten. A revoked or forgotten app gets `401 unknown_client`. Pair again
from CodeGraff Settings or run the matching `--pair-only` command for a
stdio client. Normal tool requests won't start a new pairing after revocation.
