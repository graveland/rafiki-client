# Rafiki client

A native macOS and iOS SwiftUI app for rafiki. It talks directly to `rafikid` over Connect
and is the daily driver: watch agents, read and steer their transcripts, answer questions,
and spawn new agents.

- `App/`: SwiftUI views, the menu bar item, the question popup, the hotkey, notifications
  and the app model. `App/` is a file system synchronized group, so a new file under it
  needs no project edit.
- `RafikiKit/`: the local Swift package with every rule that can be decided without a
  view: server profiles and the Keychain, the cache, the agent tree, the question fold,
  the session object, the composer, the spawn form and the macOS parts. Tests live in
  `RafikiKit/Tests/RafikiKitTests`.
- `scripts/stamp.sh` writes the version, the app commit and the rafiki commit into the built
  Info.plist; About shows them with the protocol epoch.

## Requirements

- Xcode with the macOS 15 and iOS 18 SDKs and Swift 6.
- Nothing else: SwiftPM fetches rafiki's Swift SDK from GitHub, at the release named in
  `RafikiKit/Package.swift`.

## Versions

The app has the version of the rafiki release that its SDK comes from: app 0.9.20 is built and
tested against `rafikid` v0.9.20. The app's own releases for one rafiki version are numbered:
`make tag` tags the commit `v0.9.20-1`, then `v0.9.20-2`, and About shows that name. Apple allows
no suffix, so the last part is the build number and TestFlight shows 0.9.20 (2). The app also works with any other `rafikid` of the same protocol epoch
(`RafikiProtocol.epoch`). On another epoch the two refuse each other, and the app says which
side is older and which release it was built for.

To move to a new rafiki release, change the version in `RafikiKit/Package.swift`, then run
`swift package --package-path RafikiKit resolve` and
`xcodebuild -project Rafiki.xcodeproj -scheme Rafiki -resolvePackageDependencies`, and commit
both `Package.resolved` files.

To work on the SDK, name a rafiki checkout:

```
export RAFIKI_SDK_PATH=~/home/rafiki
make check
```

About then shows the commit of that checkout, marked `-dirty` when it has changes. Such a build
changes the `Package.resolved` files; do not commit that.

## Make targets

| Target | What it does |
|---|---|
| `make check` | The gate: lint, RafikiKit tests, macOS build and iOS build |
| `make lint` | `swift format lint --strict` over App, RafikiKit sources, tests and Package.swift |
| `make test-kit` | `swift test --package-path RafikiKit` |
| `make build-macos` | `xcodebuild` for a generic macOS destination, unsigned |
| `make build-ios` | `xcodebuild` for a generic iOS destination, unsigned |
| `make deploy-ios` | Release build for the phone, uploaded to TestFlight |
| `make deploy-macos` | Release build installed in `/Applications` on this Mac, then started or restarted |
| `make deploy` | Both |
| `make tag` | Tags the commit as the next release for the pinned rafiki version |
| `make sideload` | Release build on a connected phone, without TestFlight |
| `make icon` | Redraws the app icon from `scripts/icon.swift` |

`xcodebuild` prints CoreSimulator and IDERunDestination noise and a MarkdownUI
isolated-conformance warning; judge a build by its exit code.

## TestFlight

Uploads sign in with an App Store Connect API key, named in a `.env` file that git ignores:

```
ASC_KEY_PATH=<path to AuthKey_....p8>
ASC_KEY_ID=<key id>
ASC_ISSUER_ID=<issuer id>
```

The first upload is made by hand, because the command line can create neither the app record nor
the App Store profile:

1. In Xcode, Settings, Accounts, add the Apple account.
2. `make archive`, then `open build/Rafiki.xcarchive`.
3. In the Organizer: Distribute App, App Store Connect, Upload, with automatic signing.
4. In App Store Connect, add yourself to an internal TestFlight group.

After that `make tag` and `make deploy-ios` are enough. App Store Connect raises the build number
when it is taken, and lists a build only once it is processed.

## Running the app

Mac: open `Rafiki.xcodeproj`, choose the `Rafiki` scheme and the My Mac destination, and
run. Or build with `make build-macos` and open
`build/xcode/Build/Products/Debug/Rafiki.app`. To talk to a daemon on this machine, add a
server at `http://127.0.0.1:<port>` using the port of `rafikid`'s HTTP listener; cleartext
to loopback is allowed on macOS and in the iOS simulator, and refused everywhere else.
Tokens are kept in the login keychain. Run a signed build from Xcode: macOS asks for
permission again each time an unsigned build that reads a saved token changes.

Phone: connect the device, select the `Rafiki` scheme and the device destination in Xcode,
and pick your team in Signing and Capabilities. `make build-ios` only compile-checks the
iOS target. Browser
sign-in on a phone needs the app to stay alive while you switch to an authenticator app; if it
does not come back signed in, paste a token from `rafiki token mint` instead.

## Keyboard on the Mac

| Keys | Action |
|---|---|
| Shift-Command-R | From any app: show Rafiki on the current agent, or hide it. Settings changes it |
| Control-Option-Space | From any app: open or close the quick prompt. Settings changes it |
| Command-N | New agent, with the cursor in its name |
| Command-Return in the new agent form | Create the agent |
| Command-Comma | Settings: shortcuts, alerts and presets |
| Command-J | Next question |
| Command-L | Write a message |
| Command-Period | Stop turn |
| Up, Down | Move through the agent list |
| Right, Left | Expand or collapse the selected agent |
| Option-Command-Up, Option-Command-Down | Previous or next agent, from anywhere |
| Option-Command-Right, Option-Command-Left | Expand or collapse every agent |
| Shift-Command-E | Hide or show exited agents. A pinned or open one, or one with a running subagent, stays |
| Option-Command-1, Option-Command-2 | The server's agents or questions |
| Control-1 to Control-9 | Switch server |
| Command-1 to Command-9 | Open that pinned agent, ready to type |
| Shift-Command-P | Pin or unpin the agent |
| Command-E | Edit the agent |
| Shift-Command-Period | Stop the agent |
| Shift-Command-Delete | Close the agent |
| Command-V in the message box | Attach the image on the clipboard |
| Shift-Return in the message box | Start a new line |
| Escape | Close the question or form |
| Command-1 to Command-9 | In a question: answer with that option |
| Up, Down | In a question: pick the option above or below |
| Page Up, Page Down | In a question: scroll the question |
| Command-0 | In a question: answer in your own words, or go to that field when it is empty |
| Command-Return | In a question: answer with the selected option. Every answer carries all the text typed for the question |
| Command-Left, Command-Right | In a question: previous or next question. In a field with text they move the cursor; add Option to change question from there too |

## O.2 checklist on a real daemon

Run the Mac app and the phone app against a real `rafikid` and follow each line. Each line
is an action and what should happen.

- Add a server with a wrong token: the form refuses to save and says the token is wrong.
- Add the same server with the right token: it is saved, checked with one `ListChildren`,
  becomes active and the agent list loads.
- Open a running agent and scroll up: two older pages load as you reach the top while the
  visible rows stay in place. An arrow at the bottom right goes back to the newest row; it is
  filled when a message came in below, and gone at the bottom.
- Send a message with Send: it goes as a STEER and the transcript shows it. Queue a
  message with Queue: it goes as a PROMPT. Start a turn and press Stop turn: the turn
  stops and the agent stays.
- Type `/clear` and press Return: it is sent as a PROMPT and the transcript is cleared.
- Restart `rafikid` while the app is open: the agent list and transcript come back by
  themselves and the header stops saying Reconnecting.
- Switch Wi-Fi off and on: the app reconnects by itself after the network returns.
- Sleep and wake the Mac: the session resumes and the agent list refreshes.
- Put the phone in the background for ten minutes, then return: the app refreshes the
  agent list and transcript.
- Answer or withdraw a question on the web while its sheet is open in the app: the sheet
  moves to the next question, or closes when none is left. With text typed for it, the
  page stays and keeps the text.
- Answer a question group with Accept all recommended: every member is answered at the
  revisions in the drafts, and the button is gone once any member has its own pick or
  comment.
- Expire a token with `rafiki token revoke` and sign in again with text in the composer:
  the sign-in form shows over the content, the cache and the composer text survive, the
  new session is used for sending, and the text sends.
- Spawn an agent with a preset: the preset sets the kind, the agent is created, the form
  shows any daemon warnings, the prompt is sent as a PROMPT, and the new agent is
  selected.
- Open the new agent form again: the preset, directory and executor of the last agent are
  filled in, and another preset brings back the directory and executor it was last used with.
  An executor that is no longer connected has to be chosen again before the agent can be made.
- Change the model or budget in the new agent form and choose "Save as preset": the editor
  opens with those choices, and the saved preset becomes the form's preset.
- Presets, in Settings on the Mac and in the menu on the phone: make, edit, duplicate and
  delete one. Names with a colon are worker seats, listed only when asked for. A preset that
  changed somewhere else since it was opened is not overwritten.
- Edit an agent: the dialog opens on its current name, budget and settings, Save sends only
  what changed, and a refused value keeps the dialog open with the rest still typed.
- Pin three agents, one with subagents: they move to the top, a drag puts them in order, the
  order survives a restart, and Command-1 to Command-3 open them with the cursor in the
  message box.
- Watch an agent work: its row and the line above the message box move, the line names what
  runs, a command that exits non-zero is orange with its code, and a call that did not go
  through is red.
- Click the line of a waiting agent: it lists the jobs with their command, machine and time,
  the wakeups or the busy subagents, and "Show in transcript" goes to the call that started
  one. An open question or a reached budget opens its own dialog.
- The ring beside Send shows how full the agent's context window is, orange from the level where
  rafiki warns the agent and red from 90%. A click gives the numbers with Compact and Clear, and
  an agent past its warning level shows the percentage in the list.
- On the phone, a badge over the agent list counts the questions that await an answer and opens
  the one that has waited longest. "Questions" in the menu lists them all.
- Click the Claude usage gauges: the popover says when each limit resets.
- Change the model in Edit: a Claude agent restarts on another `claude-` model and stays the
  same agent; any other change puts a new agent in its place, with its name, pin, subagents
  and conversation. The dialog says which before Save.
- Clone an agent: the copy opens with the conversation and the source goes on as it was.
- Clear and compact a conversation from the menu; Clear asks first.
- Pick a model in the new agent form: search by part of a name, change a filter, and pick
  with the arrow keys and Return on the Mac.
- Stop an agent with a rate limit: its row and its transcript say when the daemon resumes it.
- Stop and close an agent that has subagents: Stop agent and Close ask first,
  name the agent and offer "and its N subagents"; Close stops a live agent before closing.
- On the Mac check the menu bar count shows the number of questions awaiting an answer and
  hides at zero, the Quick prompt shortcut opens its panel, sends, and closes the panel
  on a second press, the question popup appears without taking keyboard focus, and a new
  question arrives as a notification.
- Press Command-Shift-R in another app: Rafiki comes forward with the cursor in the message
  box, also from hidden, minimized and closed. A second press hides it and the other app has
  the keyboard again. The quick prompt still opens while Rafiki is hidden.
