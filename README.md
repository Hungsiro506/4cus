# 4cus

A keyboard-first Mac work planner for several companies and a built-in Personal organization (Development and Life). It keeps one queue of tasks, shows them on a day and week timeline around your focus time and calendar busy time, brings parked and near-deadline work back, and lets a cheap model review only the chat messages that tag you. Accepted work becomes a normal task that Claude can pick up in a resumable session.

## Requirements

- macOS 15 and Xcode 16 or newer
- XcodeGen (`brew install xcodegen`)
- Node 22 or newer for the helper (Node 24 was used while building)

## Build and run

1. Build the helper once:

   ```
   cd agent
   npm install
   npm run build
   ```

2. Generate the project and open it:

   ```
   xcodegen generate
   open Fourcus.xcodeproj
   ```

3. Run the `Fourcus` scheme. The app finds the helper through the folder recorded at build time. If you move the repository, set the folder under Settings, Watch, Helper.

To use it as a normal Mac app, run `scripts/install-app.sh`. It builds the helper and a Release app, copies `Fourcus.app` to `/Applications` (or `INSTALL_DIR`), and opens it. The app stays in the menu bar when its window is closed, so the global hotkeys keep working. Keep the repository where it is, because the app finds the helper there.

Run everything with `scripts/ci.sh all` (or `scripts/ci.sh quick` to skip `npm ci`). It typechecks and tests the helper, builds it, then runs the Swift suite, which includes tests that start the real Node helper and talk to it over the bridge. It fails on skipped tests and on a drop in test count. `scripts/install-hooks.sh` runs the quick pipeline before every push. `scripts/ci.sh live` runs opt-in tests against the real model vendors when `GEMINI_API_KEY`, `ANTHROPIC_API_KEY`, or `OPENAI_API_KEY` is set. The plan, traceability, and manual checklist are in `docs/TEST_PLAN.md`.

## Using it

- `Control-Option-Space` opens quick capture from anywhere and `Control-Option-T` opens Today. `Cmd-K` opens the command palette. `g` then `t`, `q`, `i`, `r`, `w`, `d`, `n` jump between Today, Remaining, Inbox, Review, Week, Day, and Integrations.
- Select a row and press `1` to `4` for priority, `e` for estimate, `d` for deadline, `s` to place it on the timeline, `r` to park it with a recall time, `x` to finish, `c` to edit its context, `i` (or the Ask Claude button in the task panel) to open its Claude session.
- Review cards from the watch model appear at the top of Today and on the Review screen (`g r`). `a` accepts, `u` dismisses. A card with a blocking question becomes a parked task. The Review screen also lists the messages the model ignored, with the reason and no message text.
- Task rows carry a badge for where they came from (Slack, Teams, WhatsApp, Claude, Pasted) and a Claude session badge when a session exists.
- The Integrations screen (`g n`, or click the state at the bottom right of the window) holds a setup checklist, a guided Slack setup (copy the app manifest, paste the user token, test, pick conversations), Teams and WhatsApp status with the link code, the Claude sessions, and a link to paste a thread.
- Focus intervals are drawn on the timeline and the scheduler keeps deep work inside them. Plan mode is either deep work (one project at a time) or parallel (every project each day).
- Palette commands also cover pausing and resuming listeners and reviewing a pasted thread.

## Settings

- Organizations: names, briefs, and projects. The briefs are what the watch model reads for context.
- Calendars: sign in with Google or Microsoft (read-only). You supply your own OAuth client IDs. Several accounts can be connected.
- Watch: pick the model vendor (Gemini by default, Claude Haiku, or OpenAI), paste your API keys, add Slack user tokens, set the polling interval, pause everything. Keys and tokens go to the macOS Keychain and never into snapshots.
- Conversations: the allowlist. Each entry is one Slack channel, Teams chat or channel, or WhatsApp chat, mapped to an organization and an optional project. An empty list means nothing is read. Use "List conversations" to pick from what the account can see.
- Data: write the JSON snapshot to a folder, optionally commit it to a local git repository, and restore from it.

## How listening works

The helper is a Node process the app starts on demand. The app owns the database and is the only writer. The helper asks the app for its configuration over a newline-delimited JSON channel on stdin and stdout.

- A message reaches the model only when it tags you in a listed conversation (a Slack mention, a Teams mention, a WhatsApp mention), or when it is any inbound message in a listed direct chat.
- The model sees the tagged message, recent messages of the same thread, the organization and project briefs, and the titles of open tasks in that organization. It returns a structured decision: not relevant, or a summary with context, a next action, open questions, an optional blocking question, and a title.
- A relevant decision becomes an open review card. Nothing is scheduled until you accept. Messages judged irrelevant are remembered so they are not sent again.
- Once a day the app asks for next-step cards on up to three tasks (recall items and unscheduled P1 and P2 work).
- Claude sessions get a local MCP server (loopback only). Each turn of a session gets its own bearer token that is bound to the session's organization and revoked when the turn ends. The token is handed to the Claude process over its initialize message, never on its command line, and the organization is taken from the token rather than from a header. The master token in `~/Library/Application Support/4cus/helper.json` (mode 0600, replaced on every launch) is for tools you run yourself. Its tools can read work in the session's organization plus Personal, and can only propose cards. Scope is enforced in the app, not in the helper.
- A new conversation mapping, and every mapping after a pause, starts reading at the moment it is switched on. Messages posted before that are never sent to the model.
- When a review fails, the listener shows a fixed-words reason (for example, the model rejected the API key) until a review works again. Pasted threads are never given up on, and changing the model settings lets given-up tags be tried again.

### Deviation from the plan: Slack

The plan used `search.messages` with `mentions:me`. The helper instead reads `conversations.history` and thread replies for the listed conversations only and detects the mention itself. This keeps the read limited to the allowlist and avoids needing `search:read`. The user token needs `channels:history`, `groups:history`, `im:history`, `mpim:history`, `channels:read`, `groups:read`, `im:read`, `mpim:read`, and `users:read`.

## Not verified against live services

These pieces are covered by unit tests with fakes, or by a local end-to-end run, but have not been exercised against the real services:

- Google and Microsoft OAuth sign-in and the calendar and Graph calls behind it
- Slack, Teams (Graph chat reads), and WhatsApp (Baileys, linked-device QR) connections
- Real calls to the Gemini, Anthropic, and OpenAI structured-output endpoints, including the default model names in settings
- Claude sessions were smoke-tested once with a real Claude run, but not across long sessions or resume after app restarts

WhatsApp through Baileys is an unofficial client for linked devices. It is listen-only here and blocks every group that is not on the allowlist, but WhatsApp may still restrict the linked device.

## Layout

- `Fourcus/Domain` tasks, context, review cards, queue queries, parsers. No UI imports.
- `Fourcus/Scheduling` the deep-work and parallel proposal engine.
- `Fourcus/Persistence` GRDB store, Keychain secrets.
- `Fourcus/Calendar` OAuth and read-only calendar caches.
- `Fourcus/Bridge` the helper process, the channel, and the app side of the bridge methods.
- `Fourcus/GitSnapshot` export, restore, optional git commit.
- `Fourcus/Features` SwiftUI screens, sheets, and settings.
- `agent/src` the helper: Claude sessions, MCP server, watch model client, Slack, Teams, and WhatsApp connectors.

Zalo is out of scope.
