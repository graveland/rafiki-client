# Development

## Layout

- `App/`: SwiftUI views, the menu bar item, the question popup, the hotkey, notifications
  and the app model. It is a file system synchronized group, so a new file under it needs no
  project edit.
- `RafikiKit/`: the local Swift package with every rule that can be decided without a
  view: server profiles and the Keychain, the cache, the agent tree, the question fold,
  the session object, the composer, the spawn form and the macOS parts. Tests live in
  `RafikiKit/Tests/RafikiKitTests`.
- `scripts/stamp.sh` writes the version, the app commit and the rafiki commit into the built
  Info.plist; About shows them with the protocol epoch.
- `scripts/licenses.sh` copies the licenses of the linked libraries to `App/Licenses`, which
  About shows. `make check` fails when one is missing or out of date.

[CLAUDE.md](../CLAUDE.md) has the rules the code follows. [manual-test.md](manual-test.md) is the
list to go through against a real daemon.

## Versions

The app has the version of the rafiki release that its SDK comes from: app 0.9.21 is built and
tested against `rafikid` v0.9.21. The app's own releases for one rafiki version are numbered: `make
tag` tags the commit `v0.9.21-1`, then `v0.9.21-2`, and About shows that name. Apple allows no
suffix, so the last part is the build number and TestFlight shows 0.9.21 (2). The app also works
with older and newer servers: each side has an API level and refuses only a peer below its own
minimum (`RafikiProtocol.minDaemonLevel` for the app). Both also need the same protocol epoch, which
rafiki changes only as a last resort. When one side refuses the other, the app says which is older
and which release it was built for.

A feature that needs a newer server checks `RafikiClient.daemonAPILevel` before it is offered.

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
| `make check` | The gate: lint, RafikiKit tests, macOS and iOS builds, library licenses |
| `make lint` | `swift format lint --strict` over App, RafikiKit sources, tests and Package.swift |
| `make test-kit` | `swift test --package-path RafikiKit` |
| `make build-macos` | `xcodebuild` for a generic macOS destination, unsigned |
| `make build-ios` | `xcodebuild` for a generic iOS destination, unsigned |
| `make deploy-ios` | Release build for the phone, uploaded to TestFlight |
| `make deploy-macos` | Release build installed in `/Applications` on this Mac, then started or restarted |
| `make deploy` | Both |
| `make tag` | Tags the commit as the next release for the pinned rafiki version |
| `make sideload` | Release build on a connected phone, without TestFlight |
| `make licenses` | Copies the licenses of the linked libraries to `App/Licenses` |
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

## Running a build

Mac: open `Rafiki.xcodeproj`, choose the `Rafiki` scheme and the My Mac destination, and run.
Or build with `make build-macos` and open `build/xcode/Build/Products/Debug/Rafiki.app`. Prefer a
signed build from Xcode: macOS asks for permission again each time an unsigned build that reads a
saved token changes.

Phone: connect the device, select the `Rafiki` scheme and the device destination in Xcode, and run.
`make build-ios` only compile-checks the iOS target.

The project names the maintainer's Apple team. To sign with your own, pick your team in Signing and
Capabilities and change the bundle identifier; do not commit either.
