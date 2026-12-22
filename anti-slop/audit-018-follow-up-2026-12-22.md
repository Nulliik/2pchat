# Follow-up: UI audit 018

## Finding 1: one-shot motion for built-in emoji stickers

- **Status: fixed.** Recent messages from the built-in `moods` pack play a brief scale-and-tilt entrance when they appear in chat. Each message can claim the entrance once, and the chat keeps at most 100 claimed message IDs. The sticker settles at its original size. Sticker taps still open the existing actions, and other sticker packs keep their existing image rendering.
- The motion is skipped when Android's disable-animations setting or iOS's reduce-motion setting is active.
- Added widget tests for sticker identification, one-shot completion across rebuilds, and both reduced-motion settings.
- No additional package or artwork was added.

## Verification

- `flutter analyze`: passed with no issues.
- `flutter test`: passed, 189 tests, including the Android and iOS reduced-motion cases.
- `flutter test integration_test/peer_history_test.dart`: blocked because Flutter did not detect a supported device. Launching the available `Pixel_6` emulator did not make it available in this run.
- `dart format --set-exit-if-changed` and `git diff --check`: passed.
