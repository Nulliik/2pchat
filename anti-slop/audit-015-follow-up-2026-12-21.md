# Follow-up: UI audit 015

Approved findings: 2 first, then 1.

- **Finding 1 fixed:** the fingerprint dialog's QR code is now wrapped in tight square constraints (`SizedBox.square(dimension: 200, child: QrImageView(...))`), matching the share-invite dialog. `AlertDialog`'s `IntrinsicWidth` no longer asks `qr_flutter`'s `LayoutBuilder` for intrinsic dimensions. This fixes all entry points that open `showFingerprint` (contact menu, contact details, chat page, group member profile).
- **Finding 1 regression coverage:** new widget test `test/fingerprint_dialog_test.dart` opens `showFingerprint` and checks that it lays out and closes without exceptions while showing the QR code, contact name and safety code. Before the fix it reproduced the layout exception; after the fix it passes.
- **Finding 2 fixed:** expiring an opened one-time text keeps its queued `read` receipt and queues `expire` alongside it. `_eraseRow` now accepts `keepRead` and leaves pending `read` controls intact; both expiry paths use it: `expireOneTimeText` and the already-expired branch of `openOneTimeText`. Other erase paths keep deleting all controls for the message as before.
- **Finding 2 regression coverage:** `integration_test/peer_history_test.dart` now selects the incoming one-time tombstone by message ID instead of requiring a single remaining message; its version 5 and version 1 fixture downgrades remove the version 7 columns before reopening, so the existing `['read', 'expire']` assertion actually runs. No assertion was relaxed.

## Validation

- `flutter analyze`: no issues.
- `flutter test`: all 146 tests passed, including the new fingerprint dialog test.
- `flutter test integration_test/peer_history_test.dart -d emulator-5554`: all 7 tests passed, including `one-time text keeps its first-open deadline and queues expiry` and both schema upgrade tests.
- `flutter test integration_test/conversation_workspace_test.dart -d emulator-5554`: passed without any step skipped, including opening `details-fingerprint`.
- `flutter test integration_test/mobile_ui_test.dart -d emulator-5554`: passed without any step skipped, including the `fingerprint` screen.
- `git diff --check`: passed.
