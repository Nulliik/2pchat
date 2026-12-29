# Third-party components

2PChat itself is under the [WTFPL+](LICENSE.txt). The packages also contain the components below, under their own licenses.

TinyASR and its speech models are third-party work under their own license. The packages contain the model for Russian, English and Ukrainian; the client downloads the others from the TinyASR repository when the user confirms it.

| Component | Where | License |
| --- | --- | --- |
| [TinyASR and TinyLID](https://github.com/dkaraush/tinyasr/tree/ded454fb883c967cbb970a866170ada4b7f85fc9) | The recognizer (Android: `libvoice_asr.so`, Windows: `tinyasr.dll`), the en-ru-uk and language detection weights. Other [speech models](https://github.com/dkaraush/tinyasr/tree/ded454fb883c967cbb970a866170ada4b7f85fc9/models) are downloaded by the user | [Apache 2.0](https://github.com/dkaraush/tinyasr/blob/ded454fb883c967cbb970a866170ada4b7f85fc9/LICENSE), the models too. The license is in `assets/asr` of the APK and in `data/asr` on Windows |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Windows, Android: speech detection | [MIT](clients/flutter/assets/licenses/Silero-VAD.txt) |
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
