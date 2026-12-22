# Follow-up: UI audit 018

## Finding 1: one-shot motion for built-in emoji stickers

- **Status: fixed.** Recent messages from the built-in `moods` pack play a brief scale-and-tilt entrance when they appear in chat. Each message can claim the entrance once, and the chat keeps at most 100 claimed message IDs. The sticker settles at its original size. Sticker taps still open the existing actions, and other sticker packs keep their existing image rendering.
- A follow-up fix waits for `Image.memory` to report its first decoded frame before starting the entrance. This prevents slow image decoding from consuming the motion before the sticker is visible. An outgoing message ID is queued before sending and remains eligible across rebuilds until playback starts.
- The motion is skipped when Android's disable-animations setting or iOS's reduce-motion setting is active.
- Added widget tests for sticker identification, one-shot completion across rebuilds, and both reduced-motion settings.
- No additional package or artwork was added.

## Verification

- `flutter analyze`: passed with no issues.
- `flutter test`: passed, 191 tests, including the Android and iOS reduced-motion cases and a widget test that holds the entrance until the image-ready signal.
- `flutter test integration_test/peer_history_test.dart`: blocked because Flutter did not detect a supported device. Launching the available `Pixel_6` emulator did not make it available in this run.
- `dart format --set-exit-if-changed` and `git diff --check`: passed.
