# Notes for agents working in this repository

Lookup table. Every rule here holds today; no rule tells the history of how it came to be.

## Where things live

| Question | Rule |
|---|---|
| Where does a rule go? | Everything that can be decided without a view lives in `RafikiKit` with a test. Views hold no rules. |
| May `RafikiKit` import SwiftUI? | No. |
| May a view build a protobuf request? | No. Views call `RafikiKit` or the SDK only. |
| How are stores shaped? | `@MainActor @Observable`. The task that runs a store holds the store weakly across every `await`, so releasing the store ends the task (the `SessionLink` pattern in `sdk/swift/Sources/RafikiSDK/TranscriptSession.swift`). |
| How are views identified across a sign-in? | By server, agent and question, never by session. A half-written answer survives a client replacement. |
| Where are question rules? | `QuestionForm.swift` and `QuestionPages.swift`; drafts stay in the sheet's own state and every action uses the revision in the draft. |
| Where is markdown/filtering policy? | `MarkdownRules.swift` and `TranscriptFormat.swift`. Markdown loads no remote image and links open only for `http` and `https`. |
| Swift language mode? | Swift 6. No `@unchecked Sendable` and no `nonisolated(unsafe)` in new code outside test doubles (`StubServer`, `GatedServer`). |
| What does a tool call's icon say? | `ToolKind.swift` maps the name to a kind, `ToolOutcome.swift` reads how it ended. `ToolProgress.swift` says which call of a batch runs: a Claude agent runs its MCP calls one after the other, and a call ends before its result comes. The daemon's `is_error` means the call itself failed; a command that exited non-zero is an ordinary result ending in its exit status. |
| What does a waiting agent wait for? | `PendingWork.swift` matches jobs and schedules to the calls that started them, from the text of rafiki's own tool results and notices (`pkg/fundi/tools/jobs.go`, `bash_background.go`, `schedule.go`, `cmd/rafikid/jobwatch.go`). Change both together. |
| How does an agent change its model? | `AgentFork.swift`: a running Claude agent restarts on an Anthropic id, everything else is a fork that replaces the source, with the steps of rafiki's `cmd/rafiki/cmd_models_switch.go`. Change both together. |
| How does a claude agent's own tools get chosen? | `ClaudeToolSelection.swift`: the entry and matching rules mirror rafiki's `pkg/claudetools` (`serverMatches`) and the cockpit's `pkg/tui/claudetools_pane.go`, so change both together. `ClaudeToolSelection` holds the tri-state choice and the two lists to send, `ClaudeToolMachine` names the machine a listing asks, `ClaudeToolsView.swift` draws the checklist for a `ClaudeToolsChoosing` owner, and `AgentEditForm.saveClaudeTools` sends only the lists that changed. `SpawnForm` is the other owner: it asks `choice_only` for the planned spawn (debounced on preset, kind, executor and directory, stale answers dropped) and shows `Default:`, `Preset:` or the operator's kept choice without a prefix; an empty machine reads "this machine", and an older server says "Needs a newer server" and disables the row. The checklist lists the same planned spawn, a kept choice sends only the lists that differ from the daemon's choice, a new form starts with none, and `startPreset` carries a changed choice. `PresetForm` is the third owner: its row reads `Default` when neither list is set and otherwise both parts through `ClaudeToolSelection.presetSummary`, with an unset part as `default servers` or `default built-in`; its planned spawn carries the kind, a directory it is given (the last one used on the server, never part of the preset), the executor rule and the workspace tools, never the preset's name, and the choice query omits the two lists so the daemon answers its default; the checklist starts from the preset's stored list, or the daemon's default when the list is unset, a fresh daemon answer or listing re-bases it only when nothing is staged, Done stores a list only when the operator changed it (also when it equals the default), an untouched list stays as it was (unset stays unset, stored names stay byte for byte), `Use default` makes both lists unset, and an explicit none is a present empty list. A save keeps the `warnings` of the `SetSettingsResponse` until the form is dismissed and leaves the form open to show them, except a fork that replaces the agent, which drops them; `blocksDismissal` keeps a swipe from closing the edit sheet while saving, changed or done, the closing button reads Done after a finished save with nothing typed since, and the checklist draws warnings and the error in every listing state of a loaded form. |
| Which models does the picker list? | `ModelQuery.swift`, with the rules of rafiki's `pkg/modelquery`: a value the catalog does not give never excludes a model and sorts last. |
| How are conversations searched? | `ConversationSearch.swift` lists them with `ListConversations` and searches with `Recall` plus their names; `ConversationReader.swift` reads one by its conversation ID, so a closed agent's works too. A `Recall` passage is many messages: the reader opens at the first one with the most of the searched words. A fork from the reader is a `SpawnForm` with a `ForkSource`, which reads the source's record with `GetChild` and `include_closed` and fills in where and how it worked; a daemon that does not know the field answers not found for a closed agent, and the form asks. |
| Where does something go that is not a running agent? | On the Mac in the library window (`LibraryView.swift`), a section each. On the phone in the menu over the agent list; everything pushed there is a `Route` in the one path of `IOSShellView`. |
| How are memories approved? | `MemoryReview.swift`. A decision carries the generation and checksums of the texts that were on the screen, and is never repeated by itself. `MemoryDiff` compares bytes, because Swift calls strings equal that only look alike, and `VisibleText` spells out hidden characters with the rules of rafiki's `memoryVisibleText` (`pkg/tui/memory_review.go`); change both together. `start` reads the list and then again at every `proposal` change of `WatchTree`, which tells that something changed and not what; the Mac posts a notification for the ones that are new. |
| How are memories edited? | `MemoryBrowser.swift`, on the Mac and iPad only. A save goes through `PutMemoryGuarded` with the ID and version that were read, and sends back the metadata and expiry, because a put replaces the row. The browser keeps every `MemoryEditor`, so typed text outlives its view. |
| How are secrets edited? | `Secrets.swift`, on the Mac only. A put replaces the whole definition, so the form first checks that the version is still the one it read. A typed value lives in the form until it is stored and appears in no message. |
| How are tasks shown? | `TaskList.swift` has the rules, `TaskStore.swift` reads. The state of a task is not where it stands: one that an agent was started for stays `pending`, so `TaskStanding` also looks at who has it and at what it waits for, with the rule of rafiki's `Frontier` (`pkg/tasksdb/postgres.go`). A view calls `showList` or `showOverview` in its `.task`, which keeps the list up to date until the view is gone. Changes come over the `WatchTree` stream of `MemoryReview`, so that there is only one. The app changes no task. |
| How do notifications reach a phone? | rafiki's `docs/guide/push.md`. `PushPhone.swift` turns them on for a server and repairs what broke: it runs one step after the other, because the relay wants the calls of a phone in order. `PushRelay.swift` has the relay's calls (`PROTOCOL.md` of github.com/graveland/rafiki-relay), `App/iOS/PhoneNotifications.swift` is iOS around it. `RafikiPush` opens the sealed messages and is all that the extension in `Notifications/` links, because an extension may use little memory; its `PushMessage` and rafiki's `pkg/push/message.go` change together. |
| How does an agent tell the person something? | A notice, which nobody answers, of kind `notice` (`notify_operator`), `trouble` or `result`. `NoticeStore` holds the open ones of a server, and `see` closes one for all devices, which also keeps the phone silent. So the Mac sees a message only when macOS took its notification and somebody is at the Mac; a result stays until it is opened or dismissed, and trouble until it is over. `AppModel.seeOpenAgent` sees all notices of the agent whose conversation is on the screen. `PushPhone.choices` are the kinds a person can leave out of a phone's registration. A click carries the agent in the notification's ID. |
| When does a notification on the phone go away by itself? | `PushNotifications.fill` writes what it is about and its record IDs into the notification. `PhoneNotifications.watchQuestions` removes the ones whose records no longer wait, each kind against its own list. A list must be at least as new as the notification: questions count only while their stream is live, proposals only for notifications older than `MemoryReview.readAt`, notices only while their stream is live. In the background the server sends `closed`. |
| How does a person learn that a phone gets nothing any more? | The phone repairs itself when the app opens on it, and until then only another device can say it: `LostPhones` asks the server every five minutes, on the Mac only, and `ForYouView` shows the result. |
| How does a server know that somebody is at the Mac? | `PresenceReport.swift` says so every minute while there is input; phones then wait 45 seconds for an answer on the Mac. |
| Which agent is open? | On the Mac always one, if the list has any: whenever none is selected, `LastAgents.swift` picks the one last open on that server, else the first pinned, else the first of the list. |
| How is a message drawn? | `ChatDocument` turns its markdown into texts with tables between them, and each text is one native text view (`ChatTextView.swift`), because a selection cannot leave the view it starts in. `ChatTextStyle` gives the fonts and spaces, `ChatLayoutManager` draws code boxes, quote bars and rules, `ChatCopy` says what a copy contains. MarkdownUI draws the tables and the questions only. |
| How does the transcript scroll? | A plain `VStack` over a bounded window of rows (`TranscriptWindow.swift`), never a lazy stack: that guesses the heights of rows of very different sizes and can stop on an empty screen. |
| Text and buttons? | System text styles, never fixed font sizes. Every icon-only button has an accessibility label. |

## Rules that outlive any one change

| Rule | Detail |
|---|---|
| Never retry `Send` | `Send` carries no idempotency key. The app never retries it on its own. A failed send stays after the transcript with its error, and the operator retries, edits or deletes it. |
| Changed question is not retried | An answer or reply refused because the question changed is not retried: reload the question, keep the draft, and say that it changed. |
| Expiry is not a sign-out | On `unauthenticated` the app asks for sign-in again and keeps the cache and any composer text. |
| Slash commands | A line starting with a `/command` always goes as `SEND_MODE_PROMPT`. Everything else from Send is `SEND_MODE_STEER`; Queue is `SEND_MODE_PROMPT`. |
| Cache | For drawing only; the daemon is always right. Wiped on epoch change, explicit sign-out and server removal, not on token expiry. Files live under `<Caches>/dev.graveland.rafiki`. |
| Membership is the daemon's | `child_closed`, and a `child_spawned` that adopts children, trigger a new `ListChildren`, which is the authority on membership and parentage. |
| Presets | A put stores a whole new version, so `PresetForm` edits the row it read and sends every other field back, absent lists included (absent is "all" or "not set", empty is "none"). `PresetNames` decides what is a worker seat: a name with a colon. Under "Only these" one row reads "Chosen" and shows `PresetList.summary`: the names when there are one or two, a count for more, "None yet" for an empty list. It opens `NameChecklistView`, whose rows come from `NameChecklist` (the names the server knows, then every stored name it does not, each once, in place while the sheet is open) and whose search offers `Add "<text>"` for text that is not a row, which adds a ticked row at the end. |
| Change ordering | Apply a later change only when its `seq` is higher than the copy held. |
| Token handling | The token never appears in a log line, an error message, UserDefaults, a cache file or a URL. No analytics and no network call to any host but the saved servers' (and, during sign-in, the browser opening the identity provider; on the Mac, GitHub for updates of the app; on a phone with notifications turned on, the push relay, which gets the push token and never a server's address or token). |
| Keychain groups on iOS | The app's own group is first in `Rafiki-iOS.entitlements`, so an item without a named group, such as a token, is out of reach of the notification extension. Only permits go in the shared group. |
| Servers that are not open | One `WatchQuestions` stream each and nothing else (`OtherServerQuestions.swift`), closed while the app is suspended. Each token goes only to its own server. |
| Server address | `https://`, or `http://` to loopback only where allowed (macOS and the iOS simulator). No user info, query or fragment. Changing scheme, host or port drops the token. |
| Cache after close | After `ServerSession.close` no save and no callback may run; `close` returns only when the last save has finished so a caller can wipe the cache right after it. Expiry never wipes. |

## SDK and checkout

| Question | Rule |
|---|---|
| SDK location | The rafiki release named in `RafikiKit/Package.swift`, fetched from GitHub. `RAFIKI_SDK_PATH` builds against a checkout instead; never commit the `Package.resolved` files such a build changes. |
| App version | The first two parts of the rafiki release of the SDK, written by `scripts/stamp.sh`. `MARKETING_VERSION` in the project is never what a build shows. A new release changes `RafikiKit/Package.swift` and both `Package.resolved` files (`docs/development.md`, "Versions"). `RafikiRelease` in Info.plist is the exact one, which About and `VersionMismatch` name. |
| Server versions | `VersionMismatch` is the one place that decides a server and this app cannot work together: another epoch, a server below `RafikiProtocol.minDaemonLevel`, or a server that refuses this app's level. A control that needs a newer server checks `RafikiClient.daemonAPILevel` first: an older daemon ignores a field it does not know without saying so. |
| Build number | `BUILD` in the Makefile, the number of commits, passed to `xcodebuild`. It must rise with every release: Sparkle compares only this. Never write it into the project: a dirty tree marks the commit in About. |
| Info.plist keys | `INFOPLIST_KEY_*` settings in the project win over `Info.plist`. Set a key in both the Debug and the Release configuration. The Mac build reads `Info-macOS.plist`, so a key for both platforms goes in both files. |
| Mac updates | Sparkle, through `AppUpdater`, linked on macOS only. A pushed `v*-*` tag publishes a release that installed apps offer (`docs/development.md`, Mac releases). |
| Editing the SDK | A rafiki checkout is read only for this repository's tasks. A needed SDK change is a blocked result for the operator, not an edit. |
| Adding a library | `scripts/licenses.sh` names every library linked into the app and copies its license to `App/Licenses`, which About shows. Add the library there and run `make licenses`; `make check` fails otherwise. |
| Generated code | The app has no `.proto` files and no generated code. The SDK's generated messages and stubs are committed in rafiki and never hand-edited. |

## Xcode project

| Question | Rule |
|---|---|
| Data that leaves the device | A new place the app sends data to, or a new kind of data that the push relay keeps, changes `PRIVACY.md` and `App/PrivacyInfo.xcprivacy`. The manifest also names the reason for each use of `UserDefaults` and file dates. App Store Connect and About link to `PRIVACY.md`, so it is never renamed. |
| Adding an app file | `App/` and `Notifications/` are file system synchronized groups: adding a file under them needs no project edit. |
| Editing `Rafiki.xcodeproj` | Do not edit it to add files (no edits to `project.pbxproj` for new files). `Info.plist` is not edited either. |
| Make target to build | `make build-macos` and `make build-ios` use `CODE_SIGNING_ALLOWED=NO`. |

## Gate and hygiene

| Question | Rule |
|---|---|
| What is the gate? | `make check` (lint, `swift test --package-path RafikiKit`, macOS and iOS builds, library licenses). Judge `xcodebuild` by exit code; its device noise is not a failure. |
| Formatting | `swift format lint --strict`; the settings are in `.swift-format` (4 spaces, 110 columns). |
| Prose rules | No em dashes anywhere. Comments, log messages and error strings describe the code as it is now, never history, never a plan. No trivial comments. |
| Commits | Imperative `area: what changed`, describing the change. Stage named paths only. No AI attribution. Never push. |
| A review finding | Closed in the change that raised it: fixed or ruled out with a recorded reason, never deferred. |
| Worktrees and scratch | `.worktrees/` is gitignored; the integration branch is checked out in `.worktrees/integration`. Never commit to `main` from a task worktree. Do not put work in `/tmp`. |
| Mac shell | Use `export PATH=/opt/homebrew/bin:$PATH`; run everything on this Mac; do not use `sudo` or change the Xcode installation. |
