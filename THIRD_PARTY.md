# Third-party components

2PChat itself is under the [WTFPL+](LICENSE.txt). The packages also contain the components below, under their own licenses.

The Android package links TinyASR, which is under GPL-3.0-or-later. The WTFPL+ of 2PChat permits this combination, but whoever passes on the APK must follow the GPL for the package as a whole: include the license text, offer the complete corresponding source and add no further restrictions. The sources are this repository at the commit of the release and TinyASR at the revision linked below, which [build_tinyasr.py](clients/flutter/tool/build_tinyasr.py) downloads and builds. The source code of 2PChat itself stays under the WTFPL+. The Windows package does not contain TinyASR.

| Component | Where | License |
| --- | --- | --- |
| [TinyASR and TinyLID](https://github.com/dkaraush/tinyasr/tree/8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0) | Android: `libvoice_asr.so`, the en-ru-uk and language detection weights. Other language packs are downloaded by the user | [GPL-3.0-or-later](https://github.com/dkaraush/tinyasr/blob/8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0/LICENSE) with [app store permission](https://github.com/dkaraush/tinyasr/blob/8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0/LICENSE-EXCEPTION.md). The APK contains both notices in `assets/asr`. |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Android speech detection | [MIT](clients/flutter/assets/licenses/Silero-VAD.txt) |
| [Yggdrasil](https://github.com/yggdrasil-network/yggdrasil-go) | Windows: v0.5.15, `2pchat_mesh.exe`. Android: commit `b88fec63`, `libgojni.so` | LGPLv3 with an exception for combined works |
| [wireguard-go](https://git.zx2c4.com/wireguard-go/) (tun, netstack) | Windows, Android | MIT |
| [Tor](https://www.torproject.org/) | Windows: Tor Expert Bundle 16.0.3, with its notices in the folder `tor`. Android: [tor-android](https://github.com/guardianproject/tor-android) 0.4.9.11 | BSD 3-Clause |
| [Lyrebird](https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird) | Windows: in the Tor bundle. Android: `lyrebird-android` 0.6.2 | BSD; see its repository |
| [Flutter](https://github.com/flutter/flutter) and [Dart](https://dart.dev/) | both | BSD 3-Clause |
| [yamux](https://github.com/hashicorp/yamux) v0.1.2 | core | MPL 2.0 |
| [go-bencode](https://github.com/trim21/go-bencode) v0.1.2 | core | MIT |
| [golang.org/x](https://pkg.go.dev/golang.org/x) crypto, net, sys | core | BSD 3-Clause |
| Microsoft Visual C++ runtime | Windows | Microsoft redistributable terms |
| [SQLCipher Community Edition](https://www.zetetic.net/sqlcipher/) | Windows, Android via sqlite3 3.9.2 | [BSD-style license](clients/flutter/assets/licenses/SQLCipher.txt) |
| [OpenSSL](https://openssl-library.org/) | SQLCipher on Windows and Android | [Apache 2.0](clients/flutter/assets/licenses/OpenSSL.txt) |
| [SQLite](https://www.sqlite.org/) | both | public domain |

Dart packages and their versions are in [pubspec.lock](clients/flutter/pubspec.lock), Go modules in [go.mod](2pchatGO/android/core-go/go.mod) and [mesh_go/go.mod](clients/flutter/windows/mesh_go/go.mod). The source of every component is at the link or in the package registry under that version.
