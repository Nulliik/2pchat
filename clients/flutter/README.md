# 2PChat Preview

Клиент 2PChat для Windows и Android. Интерфейс на Flutter, сеть, шифрование и группы — в [ядре на Go](../../2pchatGO/android/core-go), которое собирается вместе с приложением.

## Что нужно для сборки

- Flutter 3.50.1 (Dart 3.14).
- Go по `2pchatGO/android/core-go/go.mod`.
- Windows x64: Visual Studio Build Tools с C++ и MinGW-w64 GCC в PATH.
- Android: Android SDK 37 и NDK той версии, которую просит Flutter.

```powershell
flutter pub get
flutter run -d windows
flutter run -d <android-id>
```

Для Tor на Windows после сборки выполните `tool\prepare_windows_tor.ps1 [-RunnerDirectory <папка сборки>]`: скрипт скачает Tor Expert Bundle и сверит SHA-256. В APK Tor уже есть.

## Выпуск

```powershell
powershell -ExecutionPolicy Bypass -File clients\flutter\tool\package_release.ps1
```

Скрипт собирает архив Windows с Tor и APK для каждого процессора, пишет `SHA256SUMS.txt` и проверяет, что в пакетах нет имени пользователя компьютера. Результат — в папке `release`.

APK подписывается, если есть `clients/flutter/android/key.properties`. В репозиторий он не входит:

```properties
storeFile=<путь к хранилищу ключей>
storePassword=...
keyAlias=...
keyPassword=...
```

Без него APK остаётся неподписанным. Ключ нельзя терять: без него обновить установленное приложение невозможно.

### Обновления

Приложение раз в день ищет на GitHub выпуски с тегом `flutter-v<версия>` и принимает только подписанные ключом проекта (Ed25519). Он создаётся один раз, хранится вне репозитория, и без него обновлять установленные приложения нельзя:

```powershell
cd 2pchatGOndroid\core-go
go run ./cmd/2pchat-release key <файл ключа>
```

Команда печатает открытый ключ для `pkg/update/key.go`. Пока он пуст, обновления не предлагаются. Версия задаётся в `pubspec.yaml` и `lib/update/update_service.dart`. Номер сборки после `+` в `pubspec.yaml` растёт с каждым выпуском, иначе Android не примет обновление. Выпуск подписывается при упаковке, в релиз входят все файлы из папки `release`:

```powershell
powershell -ExecutionPolicy Bypass -File clientslutter	ool\package_release.ps1 -Key <файл ключа> -Notes <файл описания>
```

## Где данные

| Система | Каталог |
| --- | --- |
| Windows | `%LOCALAPPDATA%\2PChat\Preview` |
| Android | закрытый каталог приложения, без резервного копирования |

Ключ профиля, тексты, контакты и ключи маршрутов запечатаны DPAPI или Keystore. Открыты время, номера и состояние доставки сообщений, а также записи локальных чатов.

Для проверки на одном компьютере запустите два окна с `--profile=alice` и `--profile=bob`.

## Как найти собеседника

Откройте «Найти друга», запустите канал и покажите приглашение (ссылка или QR-код). Сверьте полные отпечатки по доверенному каналу на обеих сторонах. Адрес можно найти в локальной сети, через трекеры и DHT по общему коду, через сервер rendezvous или ввести вручную. Трекер, DHT и сервер видят ваш адрес и время запроса.

Сервер rendezvous: `go build ./cmd/2pchat-rendezvous` из каталога ядра. По умолчанию слушает `127.0.0.1:40960`, для Yggdrasil адрес задаётся флагом `-listen`.

## Устройство

- `lib/engine` — связь с ядром. Ключи и кадры протокола в Dart не попадают.
- `lib/messenger`, `lib/groups`, `lib/chat` — переписка, группы и экраны.
- `lib/network` — каналы, узлы, трекеры, трафик.
- `windows/mesh_go` — узел Yggdrasil для Windows, отдельный процесс без прав администратора.
- `android/app/src/main/kotlin` — каналы, фон, хранение и медиа на Android.

## Проверки

```powershell
flutter analyze
flutter test
flutter test integration_test/groups_test.dart -d windows
powershell -ExecutionPolicy Bypass -File tool\verify_windows.ps1 [-Stress]
```

`verify_windows.ps1` запускает проверки Go и Flutter, сборки и интеграционные тесты. Не запускайте `flutter test` на телефоне с нужной перепиской: инструмент удаляет приложение вместе с данными.
