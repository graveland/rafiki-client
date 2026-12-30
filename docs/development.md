# Development

## Layout

- `App/`: SwiftUI views, the menu bar item, the question popup, the hotkey, notifications
  and the app model. It is a file system synchronized group, so a new file under it needs no
  project edit.
- `Notifications/`: the extension of the phone app that decrypts a notification before it shows.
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

The version of the app is the first two parts of the rafiki release that its SDK comes from: app
0.10 is built and tested against `rafikid` v0.10.0. Apple reviews each new version for external
testers, so a new rafiki patch release changes only the build. The build number is the number of
commits. It has to rise with every release: an installed Mac app compares only this number to find an
update. About and TestFlight show both, as in 0.10 (140), and About names the exact rafiki release.

`make tag` tags the commit with both, as in `v0.10-140`, and wants a section of that name at the top of
`CHANGELOG.md`. The commit that adds the section counts too, so its number is
`git rev-list --count HEAD` plus one before that commit is made.

The app also works with older and newer servers: each side has an API level and refuses only a peer below its own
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
| `make tag` | Tags the commit as a release, `v<version>-<build>`, once `CHANGELOG.md` has its section |
| `make sideload` | Release build on a connected phone, without TestFlight |
| `make licenses` | Copies the licenses of the linked libraries to `App/Licenses` |
| `make icon` | Renders the app icon from the drawings in `scripts/icon` |

`xcodebuild` prints CoreSimulator and IDERunDestination noise and a MarkdownUI
isolated-conformance warning; judge a build by its exit code.

## TestFlight

Uploads sign in with an App Store Connect API key, named in a `.env` file that git ignores:

```
ASC_KEY_PATH=<path to AuthKey_....p8>
ASC_KEY_ID=<key id>
ASC_ISSUER_ID=<issuer id>
```

The first upload is made by hand, because the command line cannot create the app record:

1. In Xcode, Settings, Accounts, add the Apple account.
2. `make archive`, then `open build/Rafiki.xcarchive`.
3. In the Organizer: Distribute App, App Store Connect, Upload, with automatic signing.
4. In App Store Connect, add yourself to an internal TestFlight group.

`ExportOptions.plist` names the App Store profiles of the app and of its notification extension,
"Rafiki App Store" and "Rafiki Notifications App Store", and an Apple Distribution certificate from
the keychain. Automatic signing would need a key that may use Apple's cloud signing. Profiles expire
with the certificate and are void when a capability of the App ID changes. Then make new ones with
the same names on the developer site and open them once with Xcode.

After that `make tag` and `make deploy-ios` are enough. App Store Connect raises the build number
when it is taken, and lists a build only once it is processed.

## Mac releases

The Mac app is downloaded from GitHub and updates itself with [Sparkle](https://sparkle-project.org).
Pushing a release tag starts `.github/workflows/release.yml`, which runs `scripts/release-mac.sh`:
archive, sign with the Developer ID, notarize, zip, and write `appcast.xml`, the list of updates.
Both files go to a GitHub release. Its notes are the sections of `CHANGELOG.md` since the last published
release, and the appcast carries the same text for the update window. To correct the notes of a release
that is out, change both the release and its `appcast.xml`. Installed apps read the appcast of the latest
release, so a release marked as a prerelease or draft is not offered to them. The phone app is not part
of this; upload it with `make deploy-ios`.

GitHub gives up on a job that waited 15 minutes for a Mac. `scripts/release-retry.sh` starts the job of
the newest tag again when that happened, and does nothing otherwise. On the host `dev` a systemd user
timer, `release-retry.timer`, calls a copy of it in `~/.local/bin` every five minutes; its log is
`journalctl --user -u release-retry`. It reads `GH_TOKEN` from `~/.config/release-retry.env`: a
fine-grained token for this repository alone, with the permission "Actions: read and write".

The workflow reads its secrets from the `release` environment, which only `v*` tags may use:

| Secret | Content |
|---|---|
| `MACOS_SIGN_P12`, `MACOS_SIGN_PASSWORD` | The Developer ID Application certificate with its key, in base64, and its password |
| `MACOS_NOTARY_KEY`, `MACOS_NOTARY_KEY_ID`, `MACOS_NOTARY_ISSUER_ID` | An App Store Connect API key, the `.p8` file in base64 |
| `SPARKLE_KEY` | The private half of `SUPublicEDKey` in `Info-macOS.plist` |

To test the secrets without a release, start the workflow by hand from a ref the environment allows: it
does everything except publish.

An installed app accepts only an update signed with `SPARKLE_KEY`. Keep a copy of it away from
GitHub, which never shows a secret again: without it, installed apps cannot be updated.

A debug build never looks for updates. To try an update without a release, make two builds with their
own bundle identifier and different `BUILD` numbers, write an appcast for the newer one with
`generate_appcast`, serve it on 127.0.0.1, and start the older one with `-SUFeedURL <url>
-SUEnableAutomaticChecks YES -SUAutomaticallyUpdate YES`. It installs the update when it quits.

## Running a build

Mac: open `Rafiki.xcodeproj`, choose the `Rafiki` scheme and the My Mac destination, and run.
Or build with `make build-macos` and open `build/xcode/Build/Products/Debug/Rafiki.app`. Prefer a
signed build from Xcode: macOS asks for permission again each time an unsigned build that reads a
saved token changes.

Phone: connect the device, select the `Rafiki` scheme and the device destination in Xcode, and run.
`make build-ios` only compile-checks the iOS target.

The project names the maintainer's Apple team. To sign with your own, pick your team in Signing and
Capabilities and change the bundle identifier, also of the `RafikiNotifications` target, whose
identifier starts with that of the app; do not commit either.

## Notifications

A phone app gets notifications only through the relay that has the push key of its bundle identifier.
A build of your own needs its own [relay](https://github.com/graveland/rafiki-relay), named in the build
setting `PUSH_RELAY_URL` and in `push.relays` of the server.

The simulator has no App Attest, so the published relay refuses it. `cmd/simrelay` in the relay's
repository accepts it and delivers with `xcrun simctl push`: start it, build the app with
`PUSH_RELAY_URL=http://127.0.0.1:18037` and start `rafikid` with `RAFIKI_PUSH_RELAYS` set to the same.
