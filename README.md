<img src="docs/images/icon.png" width="128" alt="">

# Rafiki for Mac, iPhone and iPad

A native app for [rafiki](https://github.com/graveland/rafiki), which runs coding agents on your
own machines. The app is a window onto your rafiki server: it does nothing without one.

- Follow agents and their subagents live, with every tool call and its result.
- Write to an agent while it works, attach images, stop a turn.
- Answer the questions agents ask, from a popup or a notification on the Mac and a notification on
  the phone, and get told when an agent finished, failed, or wants you to know something.
- Start agents from presets, change their model or budget, clone and compact them.
- See what a waiting agent waits for, how full its context is, and your Claude usage limits.
- See the tasks of an agent beside its conversation, and search those of every
  agent and project: who works on them and what they wait for.
- Search every conversation the server keeps, also those of closed agents, and
  fork one to continue it with a new agent.
- Approve or reject the changes agents propose to your standing instructions, and on the Mac and iPad
  browse, edit and restore all memories.
- Set up the secrets agents may use, on the Mac. Values are never shown again.
- Use several servers side by side.

The app talks only to the servers you add, with two exceptions that you can turn off: the Mac app asks
GitHub for new versions of itself, and a phone with notifications turned on registers with a
[relay](https://github.com/graveland/rafiki-relay) that passes them to Apple. Their texts are encrypted
by your server for your phone. The app has no analytics, and tokens are kept in the Keychain. See the
[privacy policy](PRIVACY.md).

## Requirements

- macOS 15, or iOS or iPadOS 18.
- A rafiki server (`rafikid`). App 0.9.29 is built for `rafikid` v0.9.29 and works with older and newer
  servers too; when one is too old or too new, the app says which side to update.

## Install

**Mac:** download `Rafiki-<version>.zip` from the
[latest release](https://github.com/graveland/rafiki-client/releases/latest), unzip it and move Rafiki
to Applications. It is signed and notarized, and offers new versions by itself.

**iPhone and iPad**, or your own build: use Xcode.

```
git clone https://github.com/graveland/rafiki-client.git
cd rafiki-client
open Rafiki.xcodeproj
```

Pick your own team in Signing and Capabilities, change the bundle identifier, choose the `Rafiki`
scheme and your Mac or phone, and run. Xcode fetches the libraries itself.

## Connect to a server

[Installing rafiki](https://github.com/graveland/rafiki/blob/main/docs/guide/install.md) sets up a
server. Then add it in the app:

- **Address:** `https://` and the server's name. The Mac app also accepts `http://127.0.0.1:<port>`
  for a server on the same Mac, with the port of `rafikid`'s HTTP listener (8035 by default).
- **Token:** the output of `rafiki token mint`. A server with single sign-on also offers sign-in
  through the browser. On a phone that needs the app to stay alive while you switch to an
  authenticator app; if it does not come back signed in, paste a token instead.

**Notifications on the phone** are in the menu over the agent list, with a switch for each server. The
server needs rafiki 0.9.23, and 0.9.24 for messages from agents,
and 0.9.25 for results, trouble and memory approvals.

A phone needs `https://`.
[Deploying rafiki](https://github.com/graveland/rafiki/blob/main/docs/guide/deployment.md) covers
running a server that other devices can reach.

## Documentation

- [Keyboard shortcuts](docs/keyboard.md)
- [Development](docs/development.md): layout, make targets, versions and releases
- [Manual test](docs/manual-test.md)

## License

[Apache License 2.0](LICENSE). The licenses of the libraries in the app are in
[App/Licenses](App/Licenses) and in the app under About, Licenses.
