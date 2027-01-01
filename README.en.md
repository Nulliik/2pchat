<div align="center">

<img src="site/img/icon.png" width="96" height="96" alt="">

# 2PChat

**A P2P messenger without a central server, for Windows and Android**

[Русский](README.md) · **English**

[Website](https://nulliik.github.io/2pchat/en/) · [Releases](https://github.com/Nulliik/2pchat/releases) · [Docs (in Russian)](docs/README.md) · [Security](SECURITY.md)

<img src="site/img/desktop-en.webp" width="860" alt="2PChat on Windows: the chat list and a conversation">

</div>

Messages, files and groups travel directly between devices over encrypted sessions: over a direct link, Yggdrasil or Tor. No phone number or email is needed to sign up.

> [!WARNING]
> This is a preview (2PChat Preview). It has had no independent audit; do not rely on it where a mistake is dangerous.

<div align="center">
<table>
<tr>
<td align="center"><img src="site/img/phone-en.webp" width="300" alt="A private chat on a phone"><br>Private chat, light theme</td>
<td align="center"><img src="site/img/group-en.webp" width="300" alt="A group with a poll on a phone"><br>Group with a poll, dark theme</td>
</tr>
</table>
</div>

## Features

- **Private chats:** text, replies, edits, reactions, files up to 100 MiB, albums, voice messages, video, stickers, view-once messages, wallpapers.
- **Speech to text:** transcribe voice messages on Windows and Android. Dictate replies on Android. Recognition runs on your device. Russian, English and Ukrainian are built in.
- **Groups:** roles, polls, attachments, mentions, forwarding. Members who do not know each other connect only over Tor, and only if both chose to.
- **Finding people:** by a `name#code` address, by an invitation (link or QR code), on the local network, through BitTorrent trackers, Mainline DHT or your own rendezvous server.
- **On your device:** an app lock and an erase code.
- **Delivery:** if the other person is offline, the message waits on your device.

## Routes

| Route | Where it works | Who sees your IP address |
| --- | --- | --- |
| Direct | A local network, or the internet with an open port | The other person |
| Yggdrasil | Behind any router | The Yggdrasil nodes you connect to |
| Tor | Over the Tor network, with bridges if it is blocked; slower to connect | The Tor entry relay or bridge |

The app uses the best route you allow. You can restrict the route for everyone or for a single contact; no fallback is used then.

## Installation

Windows x64 and Android 7 or later are supported. Builds are published in [Releases](https://github.com/Nulliik/2pchat/releases) under `flutter-v<version>` tags. Before upgrading from 0.1.0 or 0.1.1, back up your profile. Older versions cannot open the encrypted databases.

To build from source:

```sh
git clone https://github.com/Nulliik/2pchat
cd 2pchat/clients/flutter
flutter pub get
flutter run -d windows
```

Build requirements, building the APK and data locations: [clients/flutter](clients/flutter/README.md) (in Russian).

The `app-debug.apk` files tagged `v0.0.*` belong to the former Kotlin client, which is no longer developed; its source is in commit [`3db95294`](https://github.com/Nulliik/2pchat/tree/3db95294407a46007293c8c2611374d0ebb62393/2pchatGO/android). The new client installs next to it as a separate app and does not import its key, contacts or messages.

## Security

- **Private chats** are encrypted with Double Ratchet and have forward secrecy.
- **Groups** are encrypted with an epoch key that changes with the membership. There is no forward secrecy within an epoch; this is not MLS.
- **On disk,** SQLCipher encrypts the history, contacts and local chat databases, including metadata inside the tables. Windows DPAPI or Android Keystore protects database keys and selected fields. Each legacy database is converted on first open. File sizes and modification times remain visible.
- **Not hidden:** that you use the network, how much and when you exchange data; in a group, the members' fingerprints. Trackers see your IP address during a search.

See the [security policy](SECURITY.md) for details. Report vulnerabilities through the [private GitHub form](https://github.com/Nulliik/2pchat/security), not through issues.

## Repository layout

The interface is written in Flutter; networking, encryption and groups live in a Go core.

| Directory | Contents |
| --- | --- |
| [clients/flutter](clients/flutter/README.md) | Client for Windows and Android |
| [2pchatGO/android/core-go](2pchatGO/android/core-go/README.md) | Go core |
| [docs](docs/README.md) | Protocols and design |
| [site](site) | Project website |

## License

[WTFPL+](LICENSE.txt). Third-party components are listed in [THIRD_PARTY.md](THIRD_PARTY.md).
