# Privacy policy of the Rafiki app

Last changed: 28 December 2026. This is about the Rafiki app for iPhone, iPad and Mac, made by Brent
Graveland. [Earlier versions](https://github.com/graveland/rafiki-client/commits/main/PRIVACY.md) are
public.

Rafiki is a window onto a rafiki server that you or somebody you know runs. The app has no accounts of
its own, no analytics, no advertising and no tracking, and nothing is sold or shared for such purposes.

## What the app sends to your server

Everything you do in the app goes to the servers you add, and to no other rafiki server: messages, images
you attach, answers, settings, and that you are at your computer, so that notifications can wait. Whoever
runs a server can read what is on it. The server passes conversations to the AI providers that it is set
up with. How they and the server handle data is up to them, not to this app. Add only servers you trust.

## What stays on your device

- The addresses of your servers, your settings, and a copy of recent lists and conversations, so that the
  app opens quickly.
- Your login for each server, in the Keychain.

Deleting the app removes the settings and the copies. iOS and macOS can keep Keychain entries longer; to
remove a login, delete its server in the app first.

## Notifications on a phone

This part is off until you turn it on for a server. Apple delivers notifications only for the maker of an
app, so they go through a relay that we run, and then through Apple.

- **The relay stores** a key that the phone made for it, Apple's push token of the phone, which servers may
  notify it (as a public key, without a name or an address), the last number for the app icon, the day of
  the last notification and the version of the server.
- **The relay sees** the IP addresses of phones and servers while they talk to it, and when and how often
  a server notifies a phone. It uses this to limit abuse and does not store it.
- **The relay cannot read** what a notification says. Your server encrypts it for your phone.
- **Apple** sees the phone, the time, the number on the icon and the encrypted text.

Turning notifications off for a server removes its entry at the relay. What the relay has about the phone
itself is removed when Apple reports that the app is gone from it, or when you ask us.

## Updates of the Mac app

The Mac app downloaded from GitHub asks GitHub for new versions. GitHub sees your IP address, as with any
download. You can turn this off in the settings.

## What Apple gives us

If you allow it in the settings of your device, Apple sends us crash reports and usage totals. If you use
TestFlight, Apple also gives us your name and email address when you were invited with them, the kind of
device, and any feedback you send. We use this only to fix and improve the app.

## Questions and requests

[Open an issue](https://github.com/graveland/rafiki-client/issues). Issues are public, so do not write
anything private in one; say that you want a private answer, and we find a way.
