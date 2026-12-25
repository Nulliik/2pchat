# ТЗ и технический бриф для агента: восстановление UI/UX в Flutter-клиенте 2PChat

> **Статус документа:** исходный бриф и снимок состояния проекта на начало восстановления UI. Описание «текущей ситуации» ниже историческое и не отражает уже выполненные изменения; сверяйте актуальное состояние с кодом и Git. Прежний клиент, на который ссылается бриф, удалён, его код — в коммите [`3db95294`](https://github.com/Nulliik/2pchat/tree/3db95294407a46007293c8c2611374d0ebb62393/2pchatGO/android).
>
> **Где работать:** основной код клиента находится в `clients/flutter/`.
> **Целевые платформы (текущий этап):** **Android** и **Windows** (адаптивный UI/UX для мобильных и десктопных экранов; Linux на этом этапе **не делаем**).
> **Эталон дизайна и пользовательских сценариев:** предыдущая нативная версия на Jetpack Compose + Go в `2pchatGO/android/`.
> **Скриншоты-референсы:** запрашиваются у пользователя по мере проработки конкретных экранов (в дополнение к исходникам Compose в `2pchatGO/android/`).

---

## 1. Текущая ситуация: почему кажется, что «нет UI/UX»

Flutter-клиент в `clients/flutter/` **не пустой** — в нём уже реализовано ~41 000 строк кода на Dart (без учёта сгенерированной локализации), собственный FFI-мост к ядру на Go, нативная Android-обвязка (Yggdrasil, Tor/Lyrebird, фоновый сервис, шифрование, медиа) и база тестов.

Однако текущий UI сделан как **минималистичный функциональный прототип (Preview)**:
- Вместо приветственного онбординга приложение сразу открывает плоский список чатов с заголовком `2PChat`, кнопкой `Find a friend` и `Saved Messages`.
- Вместо 3-вкладочной навигации (`Chats` / `Contacts` / `Settings`) используется один экран `ChatWorkspace` с боковой панелью `ConversationList` и модальным `AlertDialog` для настроек (`SettingsDialog`).
- Вся логика тем, акцентов (`mint`, `cerulean`, `purple`, `amber`), AMOLED-режима, локализации (6 языков уже переведены в `lib/l10n/`), обоев, блокировки и т.д. либо спрятана в диалогах, либо вообще не подключена к настройкам.
- Отсутствуют фирменные визуальные элементы и микро-взаимодействия из `2pchatGO`: радар сети (`NetworkRadarWidget`), онбординг с seed-фразой, карточки настроек с подстраницами, экран маскировки, свайп для ответа в чате и т.д.

**Задача агента:** сохранить весь рабочий движок (`EngineService`, `MessengerHub`, `Groups`, `AppLock`, `SqliteChatStore`, Go-ядро, Android Kotlin-сервисы и Windows-обвязку) и поэтапно восстановить полноценный, продуманный UI/UX на уровне `2pchatGO/android` — одновременно аккуратный для мобильного Android и адаптивный для широких окон (Windows / планшеты).

---

## 2. Подробное устройство Flutter-проекта (`clients/flutter`)

### 2.1. Стек и зависимости (`clients/flutter/pubspec.yaml`)
- **SDK:** Flutter `>=3.50.0` (текущая среда: Flutter `3.50.1`, Dart `3.14.0`).
- **Ключевые пакеты:** `material_ui`, `ffi`, `sqflite_common_ffi`, `path_provider`, `file_picker`, `qr_flutter`, `intl`, `flutter_localizations`.
- **Локализация (`l10n.yaml`):** ARB-файлы в `lib/l10n/` для 6 языков: `en` (шаблон), `ru`, `de`, `es`, `fr`, `pt`. Генерация в `app_localizations.dart` (`flutter: generate: true`).

### 2.2. Связь с Go-ядром и платформой
- **Go FFI ABI:** `2pchatGO/android/core-go/cmd/2pchat-flutter/` (`main.go`, `engine_abi.go`, `media_abi.go`, `queue_abi.go`).
  - На Android собирается в `lib2pchat_preview.so` через `clients/flutter/android/app/build.gradle.kts` (`compileSdk = 37`), вместе с `yggdrasil.aar`, `tor-android` и `liblyrebird.so`.
  - На Windows собирается в `2pchat_preview.dll` + отдельные процессы маршрутов в `lib/peer/windows/`.
- **Dart FFI слой (`lib/engine/`):**
  - `engine_native.dart` — асинхронная очередь команд через два изолята (`EngineCommands`: submit + collect), чтобы долгие сетевые вызовы не блокировали UI.
  - `engine_service.dart` — типизированная обёртка над всеми командами Go-ядра и потоком событий `EngineEvent` (`IncomingMessage`, `IncomingReceipt`, `IncomingControl`, `IncomingPin`, `GroupEvent`, `ProfileChanged`, `WallpaperChanged`, `StickerPackAsked`, `VerificationReceived`, `FileEvent`, `EndpointsChanged`).
- **Нативный слой Android (`clients/flutter/android/app/src/main/kotlin/org/twopchat/twopchat_preview/`):**
  - `PreviewApplication.kt`, `MainActivity.kt` — жизненный цикл, защита экрана (`applySecure`), VPN-разрешение.
  - `EngineKeeperService.kt` — foreground-сервис фоновой работы.
  - `MeshTunnel.kt`, `MeshFilter.kt`, `SystemMeshProxy.kt`, `AndroidRoutes.kt` — Yggdrasil VPN / Proxy и Tor.
  - `MessageNotifications.kt`, `MediaChannel.kt`, `VideoFrames.kt`, `VideoTranscoder.kt`, `SealedMedia.kt`, `HistoryProtection.kt`, `AppUpdate.kt`.

### 2.3. Карта модулей в `clients/flutter/lib/`

| Каталог / файл | Что внутри сейчас | Состояние UI/UX |
| --- | --- | --- |
| `main.dart` | Запуск `TwopchatApp`, открытие `SqliteChatStore` + `MessengerHub` + `MessageNotifier`, обёртка `LockGate`. | Тема захардкожена: `twopchatTheme(Brightness.light)` / `dark`, без переключения акцентов, AMOLED, языка и онбординга. |
| `theme/twopchat_theme.dart` | Перенесены 4 цветовые схемы из `2pchatGO` (`TwopchatAccent`: `mint`, `cerulean`, `purple`, `amber`) + флаг `amoled`. | **Не подключено к UI и настройкам** — всегда используется `mint` и системная тема. |
| `chat/` | `ChatWorkspace` (адаптивный split-pane `>=760px`), `ConversationList` (сайдбар с поиском, пинами, группами, локальными чатами), `ChatThread` (локальные чаты), `MessageBubble`, `ConversationPreferences` (черновики, пины), `SqliteChatStore`. | Функционально работает, но главный экран плоский (нет нижних вкладок, профиля-карточки, радара сети). |
| `messenger/` | `MessengerHub` (1793 строки: вся оркестрация контактов, сообщений, файлов, маршрутов, обновлений), `ContactChatPage` (1080 строк), `ContactComposer`, `PairPage`, `SettingsDialog`, `ProfileDialog`, `ContactMenu`, `ContactDetails`, `MessageActions`, `MessageSearch`, `RendezvousSheet`, `TorBridgeSettings`. | `SettingsDialog` и `ProfileDialog` — простые `AlertDialog`; `PairPage` — длинная форма без визуальной иерархии; в чате нет swipe-to-reply. |
| `groups/` | `Groups` (модели, состояние, координатор), `GroupPage` (1346 строк), `GroupDetailsPage`, `GroupDialogs`, `GroupMentions`, `GroupPoll`, `GroupPerson`, `GroupShared`. | Полноценная бизнес-логика групп (упоминания, опросы, роли, приглашения, поиск), базовый Material 3 UI. |
| `network/` | `NetworkPage` (808 строк), `NetworkSettings`, `AddressCards`, `LocalAddresses`, `Socks`, `Traffic`, `TrafficPage`. | Всё на одной длинной странице карточек; нет живого радара, диаграммы диагностики и разбиения по понятным подстраницам. |
| `peer/` | `PeerMessageStore`, `PeerHistoryDatabase`, `HistoryCipher`, `LanDiscovery`, `BitTorrentSearchPanel`, `PeerAttachments`, `PeerInviteView`, `PeerNotifications`, `windows/*`. | Логика discovery (LAN, DHT, BitTorrent-трекеры, Rendezvous) работает; UI в основном текстовый/формовый. |
| `media/` | `VoiceComposer` / `Voice` / `VoiceMessage`, `VideoEditor`, `VideoPage`, `VideoTranscoder`, `MediaController`. | Базовые контролы записи/воспроизведения/редактора. |
| `pictures/` | `PictureEditor`, `PictureEdit`, `AlbumPage`, `Cutout` / `CutoutPage`. | Редактор картинок, альбомы и вырезание стикеров есть. |
| `stickers/` | `StickerPacks`, `StickerSheet`, `StickerMessage`, `StickerAnimation`, `BuiltinStickers`. | Пикер и паки стикеров есть, нет отдельной страницы управления паками как в `2pchatGO`. |
| `wallpaper/` | `ChatWallpapers`, `WallpaperPage` (5 градиентных пресетов из Kotlin-клиента, dim, blur, синхронизация с собеседником). | Работает из меню контакта, но нет в глобальных настройках оформления. |
| `lock/` | `AppLock`, `LockScreen`, `LockGate` (PIN/код, таймаут автоблокировки, таймаут неверных попыток, экстренный код стирания профиля `eraseCode`). | Работает, но настройки спрятаны в простой диалог, нет экрана маскировки (disguise). |
| `profile/` | `UserProfile`, `ContactBook`, `PreviewProfile`, `PeerInvite`, `EraseProfile`, `SealedText`. | Профиль хранит имя/about/аватар, но нет UI для backup/restore seed-фразы или экспорта бэкапа. |
| `update/` | `UpdateService`, `UpdatePage` (самообновление с проверкой Ed25519-подписи). | Базовая страница обновления. |

### 2.4. Существующие тесты (`clients/flutter/test/` и `integration_test/`)
- `test/`: `album_test.dart`, `chat_save_failure_test.dart`, `chat_style_test.dart`, `groups_test.dart`, `network_and_media_test.dart`, `peer_invite_test.dart`, `picture_edit_test.dart`, `picture_limits_test.dart`, `settings_dialog_test.dart`, `sqlite_chat_store_test.dart`, `sticker_tools_test.dart`, `tor_bridges_test.dart`, `tor_control_test.dart`.
- `integration_test/`: `chat_experience_test.dart`, `conversation_workspace_test.dart`, `engine_test.dart`, `groups_test.dart`, `local_chat_test.dart`, `lock_test.dart`, `media_test.dart`, `messenger_hub_test.dart`, `peer_history_test.dart`, `pictures_test.dart`.

> **Важно:** многие тесты ищут виджеты по `ValueKey` (например, `ValueKey('new-group')`, `ValueKey('new-chat')`, `ValueKey('conversation-search')`, `ValueKey('settings-notifications')`, `ValueKey('contact-draft')`, `ValueKey('contact-send')` и др.). При рефакторинге UI необходимо сохранять существующие ключи или синхронно обновлять тесты!

### 2.5. Состояние платформ: Android и Windows (в фокусе)

1. **Android (`clients/flutter/android/`):** полностью готов и настроен.
2. **Windows (`clients/flutter/windows/`):** полностью настроен — есть `preview_core.cmake` для сборки `2pchat_preview.dll` из Go-ядра, `windows/mesh_go/` (отдельный процесс Yggdrasil), C++ runner (`media_channel.cpp`, `media_player.cpp`, `message_notifications.cpp`, `sealed_stream.cpp`, `video_frames.cpp`, `video_transcoder.cpp`, `voice_recorder.cpp`), флаг запуска `--profile=<name>` в `main.dart` и DPAPI для шифрования локальных секретов.
3. **Linux:** в текущем этапе **не реализуется** (папки `clients/flutter/linux/` нет, добавлять её и переписывать платформенные проверки сейчас не нужно).
   - **UI/UX-слой** делаем адаптивным под **Android (mobile)** и **Windows (desktop)** — с поддержкой мыши, hover, правого клика, шорткатов (`Ctrl+Enter`, `Esc`), `NavigationRail` + split-pane на ширине `>= 760 px`.
   - **Android-специфичные пункты UI** (Yggdrasil VPN-тумблер, фоновый сервис `BackgroundMode`, баннер оптимизации батареи, `FLAG_SECURE`, смена иконки лаунчера) должны оставаться за проверкой `Platform.isAndroid`, чтобы не ломать Windows.

---

## 3. Эталон из Go+Kotlin версии (`2pchatGO/android`) — что именно нужно восстановить

Ниже — точная карта того, что было сделано в `2pchatGO/android/app/src/main/java/com/example/twopchat/` и чего сейчас не хватает во Flutter.

### 3.1. Визуальная система, темы и анимации
- **Референсы в `2pchatGO`:**
  - `theme/Color.kt`, `theme/Theme.kt`, `theme/Type.kt`, `theme/MotionTokens.kt`, `theme/ReducedMotionHelper.kt`
- **Что перенести во Flutter:**
  - Подключить `TwopchatAccent` (`mint`, `cerulean`, `purple`, `amber`), режим темы (`system` / `light` / `dark`) и `amoled` (чистый `#000000` фон + `#090A0C` surface) в глобальный контроллер внешнего вида и `MaterialApp`.
  - Сохранять настройки внешнего вида (тема, акцент, AMOLED, язык, Reduce Motion, превью ссылок, сворачивание радара) в файле настроек профиля (`PreviewProfile`).
  - Перенести кривые и длительности анимаций из `MotionTokens.kt` (`150ms` fast, `220ms` normal, `350ms` slow, `CubicBezier(0.2, 0.0, 0.0, 1.0)`), с поддержкой режима **Reduce Motion**.

### 3.2. Стартовый экран и Онбординг
- **Референсы в `2pchatGO`:**
  - `ui/main/AnimatedSplashScreen.kt`
  - `ui/onboarding/OnboardingScreen.kt`, `ui/onboarding/OnboardingProfile.kt`, `ui/onboarding/ImageCropper.kt`
- **Что перенести во Flutter:**
  - Лёгкий брендовый splash/переход при старте (без искусственного замедления загрузки).
  - Пошаговый мастер первого запуска (`OnboardingScreen`):
    1. Приветствие и выбор языка.
    2. Ввод имени профиля и выбор/обрезка аватара.
    3. Показ и подтверждение сохранения seed-фразы / ключа (или восстановление существующего профиля).
    4. Быстрая первичная настройка сети (по умолчанию авто-старт безопасных маршрутов без навязчивых системных диалогов).
  - Флаг `onboarding_completed` в профиле (при стирании профиля `EraseProfile` — снова показывать онбординг).

### 3.3. Главная навигация и вкладки (`MainScreen`)
- **Референсы в `2pchatGO`:**
  - `ui/main/MainScreen.kt`, `ui/main/MainComponents.kt` (`TabNavigationRow`)
  - `ui/main/ChatsTab.kt`, `ui/main/ContactsTab.kt`, `ui/main/SettingsTab.kt`
- **Как должно выглядеть во Flutter:**
  - **Мобильный / узкий экран (`< 760 px`):** 3-вкладочный `NavigationBar` снизу:
    1. **Чаты (`Chats`)** — с бейджем непрочитанных сообщений.
    2. **Контакты / Поиск (`Contacts`)** — добавление контакта, QR, приглашения, поиск по коду/LAN/DHT/Rendezvous.
    3. **Настройки (`Settings`)** — с красной точкой при наличии обновления приложения.
  - **Широкий экран (`>= 760 px`, Windows / планшет):** адаптивный `NavigationRail` слева + список чатов/контента + правая область активного чата (split-view сохраняется!).

### 3.4. Вкладка «Чаты» (`ChatsTab`) и живой радар сети
- **Референсы в `2pchatGO`:**
  - `ui/main/ChatsTab.kt`, `ui/main/NetworkRadarWidget.kt`, `ui/main/NetworkDiagnosticsDialog.kt`
- **Что перенести во Flutter:**
  - Верхняя панель с аватаром и именем пользователя + **Status Pill** (индикатор текущего состояния маршрутов: Direct / Yggdrasil / Tor) + быстрые кнопки (поиск, новая группа, новый локальный чат).
  - Сворачиваемый **NetworkRadarWidget** (`CustomPainter` с плавной анимацией сканирующего луча, пульсирующими узлами `Self`, `Router / UPnP`, `Trackers`, `Yggdrasil`, `Active Peers`, с учётом `Reduce Motion`). Нажатие на узел открывает диагностику маршрута.
  - Аккуратное разделение/отображение приглашений в группы, закреплённых чатов, P2P-контактов, групп и локальных заметок (`Saved Messages`).
  - Приятные пустые состояния и подсказки вместо сухого текста.

### 3.5. Вкладка «Контакты / Поиск друга» (`ContactsTab`)
- **Референсы в `2pchatGO`:**
  - `ui/main/ContactsTab.kt` (переработка текущего `pair_page.dart`)
- **Что перенести во Flutter:**
  - Структурированные карточки:
    1. **Моя визитка:** отпечаток (с разбивкой блоками по 4 символа и кнопкой копирования), кнопка показа **QR-кода / пригласительной ссылки**, список активных локальных/onion/yggdrasil адресов.
    2. **Добавить по ссылке / отпечатку / QR** (ввод вручную или вставка из буфера).
    3. **Поиск рядом (LAN)** и **Поиск по общему коду (Tracker / DHT / Rendezvous)** в виде понятных сворачиваемых карточек с пошаговыми статусами.

### 3.6. Полноценные «Настройки» (`SettingsTab` + подстраницы)
- **Референсы в `2pchatGO`:**
  - `ui/main/SettingsTab.kt`
  - `ui/main/AppearanceSettingsPage.kt`
  - `ui/main/SecuritySettingsPage.kt`
  - `ui/main/NotificationsSettingsPage.kt`
  - `ui/main/StorageSettingsPage.kt`
  - `ui/main/LanguageSettingsPage.kt`
  - `ui/main/AdvancedNetworkSettingsPage.kt`, `TorSettingsPage.kt`, `YggdrasilPeerSettingsPage.kt`, `TrackerSettingsPage.kt`, `NetworkUsagePage.kt`
  - `ui/main/StickerPackManagerPage.kt`
  - `ui/main/HelpReferencePage.kt`
  - `ui/disguise/CurrencyRatesScreen.kt`
- **Что перенести во Flutter (заменив текущий `SettingsDialog`):**
  - **Главный экран настроек:** Profile Hero Card (крупный аватар, имя, «О себе», кнопка редактирования и QR), строка поиска по настройкам (как `DeepSearchResultRow` в `SettingsTab.kt`), сгруппированные карточки разделов:
    1. **Внешний вид (`Appearance`)**: пресеты тем с превью пузырей, выбор светлой/тёмной/системной темы, 4 акцента (`Mint`, `Cerulean`, `Purple`, `Amber`), AMOLED-режим, обои по умолчанию, `Reduce Motion`, превью ссылок, показ радара на главном экране, смена иконки приложения (Android).
    2. **Сеть и маршруты (`Network`)**: наглядный экран выбора режима маршрутов, настройки Direct/UPnP, Yggdrasil (VPN/Proxy + список пиров), Tor (статус + мосты obfs4/snowflake/webtunnel), SOCKS-прокси, трафик и диагностика.
    3. **Безопасность и приватность (`Security`)**: код-пароль, автоблокировка, экстренный код стирания (`duress`), блокировка скриншотов (Android `FLAG_SECURE`), инкогнито-клавиатура, экспорт/импорт зашифрованного бэкапа или seed-фразы, **режим маскировки** (экран курсов валют `CurrencyRatesScreen`, открывающийся до разблокировки или по специальному жесту/настройке), удаление профиля.
    4. **Уведомления и фон (`Notifications & Background`)**: системные уведомления, фоновый сервис Android (`EngineKeeperService`), баннер оптимизации батареи.
    5. **Хранилище и данные (`Storage`)**: размер БД/вложений/кэша, очистка временных файлов.
    6. **Стикеры (`Sticker Packs`)**: менеджер установленных паков, импорт/экспорт.
    7. **Язык (`Language`)**: выбор из доступных локалей `AppLocalizations` (сейчас: `en`, `ru`, `de`, `es`, `fr`, `pt`).
    8. **Справка и обновления (`Help & Updates`)**: понятный гид по P2P/Yggdrasil/Tor и экран проверки обновлений.

### 3.7. Экран чата и групп (`ChatScreen` / `GroupChatScreen`)
- **Референсы в `2pchatGO`:**
  - `ui/chat/ChatScreen.kt`, `ChatHeader.kt`, `ChatInputBar.kt`, `ChatAttachmentPanel.kt`, `ChatMessageBubble.kt`, `SwipeToReplyContainer.kt`, `PinnedMessageBar.kt`, `SearchControlsOverlay.kt`, `StickerSuggestionBar.kt`, `ConnectionModeBottomSheet.kt`, `components/ChatFullscreenMediaViewer.kt`
- **Что улучшить поверх существующих `ContactChatPage` и `GroupPage`:**
  - Визуально выверенный `ChatHeader` с аватаром, статусом присутствия/транспорта и быстрым переходом в `ConnectionModeBottomSheet` / детали контакта.
  - **Swipe-to-reply** на пузырях сообщений (`MessageBubble`), плавная анимация появления новых сообщений, группировка последовательных сообщений от одного автора.
  - Аккуратная нижняя панель ввода (`ContactComposer`) с гладким переключением между голосом/текстом, панелью вложений (`ChatAttachmentPanel`) и подсказками стикеров по эмодзи.
  - Полноэкранный просмотрщик изображений/аватаров с плавным зумом и свайпом закрытия.

---

## 4. Как агенту организовать работу (порядок и правила)

### 4.1. Рекомендуемый порядок этапов
1. **Этап 0 — Изучение и baseline:**
   - Запустить в `clients/flutter`: `flutter analyze` и `flutter test`, зафиксировать зелёный baseline.
   - Посмотреть ключевые файлы: `lib/main.dart`, `lib/theme/twopchat_theme.dart`, `lib/chat/chat_workspace.dart`, `lib/chat/chat_sidebar.dart`, `lib/messenger/messenger_hub.dart`, `lib/messenger/settings_dialog.dart`.
   - Запросить у пользователя скриншоты старого UI (`2pchatGO`) по тем экранам, где нужна точная визуальная сверка.
2. **Этап 1 — Состояние UI-настроек и тема:**
   - Создать контроллер настроек внешнего вида/языка/флагов UI (сохраняемых локально в каталоге профиля).
   - Подключить `TwopchatAccent`, `ThemeMode`, `amoled`, `Locale` и `ReduceMotion` к `TwopchatApp` в `lib/main.dart`.
3. **Этап 2 — App Shell, Splash и Onboarding:**
   - Реализовать `NavigationBar` (mobile) / `NavigationRail` (desktop `>= 760px`) для 3 вкладок (`Chats`, `Contacts`, `Settings`).
   - Сделать `OnboardingScreen` (если необходимо добавить ABI в Go-ядро для экспорта/восстановления мнемоники — согласовать изменение `2pchatGO/android/core-go/cmd/2pchat-flutter`, иначе сначала использовать текущие методы `EngineService` и пометить seed-экспорт отдельной задачей).
4. **Этап 3 — Вкладка `Settings` и все её подстраницы:**
   - Перенести `SettingsDialog` в полноценный `SettingsTab` с `ProfileHeroCard`, поиском и подстраницами (`Appearance`, `Security`, `Network`, `Notifications`, `Storage`, `Language`, `Stickers`, `Help`).
5. **Этап 4 — Вкладка `Chats` + `NetworkRadarWidget` + `Contacts`:**
   - Оформить `ChatsTab` (шапка с профилем, статус-пилюля, сворачиваемый радар, список чатов).
   - Переработать `PairPage` во встроенную вкладку `ContactsTab` с карточками, QR и discovery.
6. **Этап 5 — Полировка экранов чата (`ContactChatPage`, `GroupPage`, `ChatThread`):**
   - Swipe-to-reply, группировка пузырей, обновлённые header/composer/attachments/viewers.
7. **Этап 6 — Проверка и регрессия:**
   - `flutter analyze` — 0 ошибок/варнингов.
   - `flutter test` — все unit/widget тесты проходят.
   - `flutter build apk --debug` — успешная сборка Android APK.
   - Визуальная проверка на Android-эмуляторе в светлой, тёмной и AMOLED темах + на русском и английском языках.

### 4.2. Жёсткие ограничения и правила безопасности
1. **Не переписывать и не ломать бизнес-логику без нужды:** `EngineService`, `MessengerHub`, `Groups`, `AppLock`, `SqliteChatStore`, протоколы доставки и шифрования работают — меняем презентационный слой и аккуратно подключаем UI-контроллеры.
2. **Никаких секретов и чувствительных данных в логах:** не логировать сообщения, отпечатки без необходимости, ключи, пути пользователя или пароли (соблюдать практику `SafeLog` / без `print` в продакшн-коде).
3. **Уважать `Reduce Motion` и `SafeArea` / `KeyboardInsets`:** все кастомные анимации (включая радар и свайпы) должны корректно отключаться или сводиться к мгновенным при включённом `Reduce Motion` или `MediaQuery.disableAnimationsOf(context)`.
4. **Адаптивность и десктопный UX (Android + Windows):**
   - Каждый экран обязан корректно работать как на ширине `360 dp` (смартфон), так и на `1280+ dp` (окно Windows).
   - На Windows сохранять двухпанельный split-view (`NavigationRail` + список + активный чат), поддержку мыши (hover-эффекты, правый клик / контекстное меню на строках и сообщениях), скроллбары и клавиатурные шорткаты (`Ctrl+Enter`, `Esc` для закрытия поиска/ответа).
   - Чисто-мобильные настройки (VPN-режим, foreground-сервис, батарея, смена иконки лаунчера, `FLAG_SECURE`) показывать только там, где они поддерживаются (`Platform.isAndroid`).
5. **Локализация:** весь новый текст UI выносить в `clients/flutter/lib/l10n/app_en.arb` и `app_ru.arb` (и синхронизировать остальные 4 `.arb` файла, чтобы `flutter gen-l10n` не ломал сборку, либо использовать fallback-переводы без пустых ключей), **не хардкодить** русские/английские строки прямо в виджетах.

---

## 5. Полезные команды для агента

Рабочий каталог для Flutter-команд: `clients/flutter`

```bash
# Подтянуть зависимости и сгенерировать l10n
flutter pub get
flutter gen-l10n

# Статический анализ и тесты
flutter analyze
flutter test

# Запуск на Android-эмуляторе
flutter emulators --launch Pixel_8
flutter run

# Тестовая сборка Android APK
flutter build apk --debug
```
