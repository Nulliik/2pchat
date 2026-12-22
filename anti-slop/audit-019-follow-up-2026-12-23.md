# Follow-up: UI audit 019

## Finding 1: partial chat deletion can leave inconsistent state

- **Status: fixed.** `MessengerHub.deleteChat` now reports completed steps and continues contact-state cleanup after individual failures. History clearing refreshes the visible conversation state after the local store is cleared. If contact deletion fails after history clearing, the UI keeps the contact and open chat, while reporting that history was cleared. If the contact was removed but later cleanup fails, the UI returns to the list and still attempts to remove the saved draft, pin, and notification override.
- A single transaction across the message store, contact book, conversation preferences, and notification settings remains out of scope because these are independent stores.

## Finding 2: per-chat notification preview override survives contact deletion

- **Status: fixed.** `PeerNotifications.forgetConversation` removes the per-conversation override through the existing serialized write queue and restores the in-memory value if persistence fails. Chat deletion invokes it after the contact has been removed.
- The settings test verifies the override is absent immediately and after closing and reopening the settings store.

## Finding 3: destructive action confirmation and outcomes lack regression tests

- **Status: fixed.** Widget tests exercise confirmation cancellation, successful history clearing, attachment-cleanup warnings, contact-removal failure after history clearing, post-removal cleanup failure, and successful deletion. Assertions cover whether cleanup callbacks run, whether the open view remains or returns to the list, and whether the UI shows a partial-failure message.
- These tests use a small widget harness around the same confirmation handlers wired by `ChatWorkspace`; they do not start a real engine or exercise a device-backed contact database.

## Verification

- `dart format --set-exit-if-changed` for the changed Dart files: passed.
- `flutter analyze`: passed with no issues.
- `flutter test`: passed, 205 tests.
- `flutter gen-l10n`: completed after adding the messages in all six ARB files. The existing configuration still reports 102 untranslated messages for German, Spanish, French, and Portuguese.
- `git diff --check`: passed.
