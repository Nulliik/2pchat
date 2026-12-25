# 16 KiB Android native libraries

Every arm64 native library must have 16 KiB or greater ELF `PT_LOAD` alignment. `clients/flutter/android/app/libs/yggdrasil.aar` is rebuilt from the official Yggdrasil Android binding at `1b921b313d983c4366207fb6c808083a30aa138b`, with submodule `yggdrasil-go` at `b88fec63ff4eb94add47191fca292fc3306ee71c`. Its `gomobile bind` command includes `-extldflags=-Wl,-z,max-page-size=16384`. It is built with `-trimpath` from a path without a user name, so that it says nothing about the computer.

`jniLibs.useLegacyPackaging = true` causes Android to extract the bundled libraries. This is required because Tor executes `libtor.so` from `nativeLibraryDir`; extracted libraries remain compatible with 16 KiB devices because their ELF loads are aligned. If packaging is changed to direct loading, the verifier additionally requires each stored ZIP entry to begin on a 16 KiB boundary.

Verify a built APK with:

```powershell
python clients/flutter/tool/verify_16k_apk.py clients/flutter/build/app/outputs/flutter-apk/app-debug.apk
```