# 4cus test plan

This plan says what is tested, where, how it runs without a person, and what still needs a human or a real account.

## Layers

| Layer | Tool | Where | Runs |
| --- | --- | --- | --- |
| Domain and scheduler unit tests | XCTest | `FourcusTests/DomainTests`, `SchedulerTests`, `TimelineTests`, `QueueScreenTests` | every push |
| Store and snapshot | XCTest with in-memory GRDB | `PersistenceTests`, `SnapshotTests` | every push |
| Calendar and OAuth | XCTest with a fake HTTP transport | `CalendarTests` | every push |
| Bridge methods (app side) | XCTest, JSON in and out | `BridgeServiceTests`, `WatchBridgeTests` | every push |
| App model behavior | XCTest on `AppModel` with in-memory store and secrets | `AppModelWatchTests`, `SessionTests`, `TimelineActionTests` | every push |
| Helper units | vitest with fake model, Slack, Graph, Baileys | `agent/test/*.test.ts` | every push, Node 22 and 24 |
| Swift to Node end to end | XCTest starts the real helper process | `HelperIntegrationTests` | every push (fails if skipped) |
| Live model vendors | vitest, real HTTPS | `agent/test/live/*.live.ts` | nightly and on demand, needs keys |
| Manual live checklist | a person | section below | before a release |

## Requirement traceability

Each row of the plan's Tests section, and the test that holds it.

| Requirement | Test |
| --- | --- |
| A message outside the allowlist never reaches the model | `watch-core.test.ts`, `slack.test.ts`, `teams.test.ts`, `whatsapp.test.ts` (unlisted conversation cases), `watch-service.test.ts` |
| An untagged message in an allowlisted channel never reaches the model | the same files (untagged cases) |
| A tag always reaches the model before a card exists | `watch-core.test.ts` |
| `relevant: false` creates no card | `watch-core.test.ts`, `WatchBridgeTests.testIgnoredMessagesAreSeenAndCannotBeFiled` |
| The same source message does not create a second card | `WatchBridgeTests.testFilingTheSameMessageTwiceIsADuplicate`, `watch-core.test.ts` duplicate case |
| `list_work` for company A omits company B | `BridgeServiceTests`, `mcp.test.ts`, `HelperIntegrationTests.testRealHelperServesMcpToolsFromTheStore` |
| Accept writes context, links the session, leaves a normal task | `DomainTests`, `SessionTests` |
| A proposal missing context is rejected | `BridgeServiceTests`, `WatchBridgeTests.testFilingWithMissingContextIsRefused`, integration test (`propose_task` incomplete) |
| A blocking question parks and sets recall | `DomainTests`, `WatchBridgeTests.testBlockingQuestionAndEstimateAreKept` |
| The scheduler ignores unaccepted reviews | `SchedulerTests` |

Additional invariants held by tests:

- The snapshot never contains API keys, Slack tokens, or the WhatsApp login (`AppModelWatchTests.testSnapshotNeverContainsKeysOrTokens`).
- The helper token file is mode 0600 and the MCP endpoint refuses calls without the bearer token (`HelperIntegrationTests`).
- A next-step card is never offered twice for the same task on the same day, and never more than three a day (`WatchBridgeTests`).
- A card may continue only a task in the same organization (`WatchBridgeTests.testExistingTaskFromAnotherOrganizationIsDropped`).
- Listeners start only when a key and an enabled chat mapping exist and they are not paused; settings changes do not start the helper before launch activation (`AppModelWatchTests`).
- The queue scope (all, inbox, organization, project) filters Today, Remaining, and Inbox but never the timeline, and changing it clears marks (`WorkScopeTests`, `ProjectManagementTests`).
- Marked tasks take precedence over the selected task for a move, a move without marks uses the selection, and moving a project keeps its tasks (`ProjectManagementTests`).
- The keys Space (mark), o (move), and ? (shortcut help) are bound (`ProjectKeysTests`). The layout of the sidebar and sheets has no automated test and is checked by hand.
- The setup checklist orders key, helper, service, conversations, and listening, reports paused and failing connectors, and the empty Review list says what to do next (`IntegrationChecklistTests`).
- The Slack manifest asks only for the documented read scopes on the user token, and a bot token or malformed token is rejected with a specific message (`SlackSetupTests`).
- Review lists cards then ignored messages, ignored messages are hidden under a project scope, tasks report their origin from an accepted card or first source, and the keys g r and g n are bound (`AiVisibilityTests`).
- Picking a conversation in Integrations adds one enabled mapping and never a duplicate, stopping then listening re-enables the same entry, and Ask Claude explains itself when no task is selected (`IntegrationsModelTests`).

## Review findings and their regression tests

Two independent reviews were run against the app and the helper. Each finding has a test that fails without the fix.

Helper (TypeScript):

- Session MCP token not on the command line, scope derived from the token, token released after the turn: `agent/test/sessions.test.ts`, `agent/test/mcp.test.ts`.
- Token file replaced with mode 0600 even when an older file was loose: `agent/test/mcp.test.ts`.
- Closed output pipe, one idempotent shutdown, exit once: `agent/test/server.test.ts`.
- WhatsApp: stop during login load, events from a replaced socket, reconnect retry, coalesced and failed login writes, wrapped messages, failed tags retried, group never direct: `agent/test/whatsapp.test.ts`.
- Slack: one failing lookup no longer stalls a conversation, long threads read from the cursor, cursors start at now and are cleared on stop, group never direct: `agent/test/slack.test.ts`.
- Teams: next-page links followed only to Graph, replies under older posts, cursors, group or channel never direct: `agent/test/teams.test.ts`.
- Pause or removal during a review drops it, failure reasons, model change resets attempts, pastes never given up: `agent/test/watch-core.test.ts`, `agent/test/watch-service.test.ts`.
- Model timeout, whole pasted thread, out-of-range priority becomes normal: `agent/test/watch-model.test.ts`.

App (Swift): see `FourcusTests/ReviewFixesTests.swift` for session scope, next-step filing, org and project mismatch, atomic task updates, Personal protection on restore, daylight saving, watcher reload, retry backoff, and SIGPIPE safety.

## Risk-based gaps and what covers them

| Risk | State | Plan |
| --- | --- | --- |
| Real Gemini, Anthropic, OpenAI structured output differs from the fakes | not covered by default | `agent/test/live/watch-model.live.ts`, run nightly with secrets, also asserts a bad key is not echoed |
| Slack, Teams, WhatsApp wire formats differ from the fakes | manual only | checklist below, run once per connector before relying on it |
| OAuth sign-in with Google and Microsoft | manual only | checklist below |
| SwiftUI views | no automated UI tests; about half of app lines are view code | keep logic in testable model files; add UI tests only if a view bug escapes |
| Timezone and daylight saving in the scheduler | partial | add fixtures for a DST change week when the first user-reported bug appears |
| Long Claude sessions and resume after restart | smoke tested once | manual checklist |
| Test count regressions and silently skipped tests | covered | `scripts/ci.sh` fails when fewer tests ran than the floor, or any test is skipped |

## Automation

One entry point, `scripts/ci.sh <stage>`, is used locally, by the git hook, and by CI.

- `scripts/ci.sh agent`: `npm ci` when needed, typecheck source, typecheck tests, vitest with a JSON report, then build the helper. Fails on any failure, skipped or todo test, or a count below `MIN_TS_TESTS`.
- `scripts/ci.sh swift`: regenerate the project with XcodeGen, run `xcodebuild test` with coverage into `build/`, print failures. Fails when the run fails, when fewer than `MIN_SWIFT_TESTS` ran, when any test was skipped (the helper integration tests skip silently when the helper is not built, so a skip is treated as a failure), or when app line coverage is below `MIN_SWIFT_COVERAGE`.
- `scripts/ci.sh all`: agent then swift. `scripts/ci.sh quick`: the same without `npm ci`.
- `scripts/ci.sh live`: the opt-in vendor tests. With no key set it does nothing, and with `REQUIRE_LIVE=1` it fails.
- `scripts/install-hooks.sh` points git at `scripts/hooks`, where `pre-push` runs `scripts/ci.sh quick`.
- `.github/workflows/ci.yml`: the `agent` job on Linux with Node 22 and 24, the `app` job on macOS 15 running `scripts/ci.sh all` with a coverage floor, and the `live` job nightly and on manual dispatch using the repository secrets `GEMINI_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`. Failed runs upload the Xcode log and result bundle.

Ratchets: raise `MIN_TS_TESTS`, `MIN_SWIFT_TESTS`, and `MIN_SWIFT_COVERAGE` whenever tests are added so a deleted test cannot pass unnoticed. The script defaults are in `scripts/ci.sh`; the coverage floor is set in the workflow.

## Manual live checklist

Run each item once when the account is first connected, and again before a release.

Models
1. Save a Gemini key, paste a thread that tags you with a clear request, and confirm one review card appears with all context fields. Repeat with an OpenAI key and an Anthropic key.
2. Paste small talk and confirm no card appears and the status line says nothing to act on.

Slack
1. Add a user token with the scopes listed in the README, list conversations, map one channel to a project, enable it.
2. Have someone mention you in that channel and in a thread reply. Confirm one card each within one polling interval and no card for untagged messages.
3. Map a direct message. Confirm every inbound message is reviewed and your own messages are not.

Teams
1. Sign in with a Microsoft account with Teams access, map a chat and a channel.
2. Mention yourself from another account. Confirm the card. Confirm an untagged message creates nothing.
3. Leave the app running past one hour and confirm the token refresh keeps working.

WhatsApp
1. Enable a mapping, scan the QR code from the Watch tab, confirm the state becomes running.
2. Mention yourself in a listed group. Confirm the card. Confirm a message in an unlisted group is never reviewed (check that no card and no model call happens).
3. Remove the linked device from the phone. Confirm the app shows a new QR code and the stored login is cleared.

Calendars
1. Connect two accounts of different vendors. Confirm busy time shows on the timeline and a disabled calendar stops contributing.

Claude sessions
1. Accept a card, open its session, and confirm Claude answers and can call the fourcus tools. Quit and reopen the app and confirm the session resumes with history.
2. Confirm Claude, started on a company task, cannot read another company's tasks.

Privacy
1. With listeners running, confirm no network traffic to the model vendor for a conversation that is not on the allowlist (for example with a proxy or Little Snitch).

## Exit criteria for a release

- `scripts/ci.sh all` is green on a clean checkout.
- The nightly live job has been green for the last three runs.
- The manual checklist passed for every connector that is switched on.
- No open item in the latest review findings is marked high.
