# Follow-up: UI audit 017

## Finding 1: numeric PIN keypad

- **Status: fixed.** Newly created numeric codes persist a numeric-mode flag and their length with the sealed lock settings. Text codes remain in text-entry mode. Existing records without this metadata keep text entry until a successful unlock identifies their code type; numeric types are then saved when storage permits.
- The lock screen now presents a digit keypad, masked progress dots, delete control, and an explicit unlock control for numeric codes. PIN input is limited to the saved code length, and the submit control is enabled only at the expected length. If a numeric erase code has a different length, either saved length is accepted.
- The erase-code hash and existing attempt throttling remain in place. A letter-based erase code keeps a route to text entry while the numeric keypad is shown.
- Added widget coverage for keypad input, deletion, code-length gating, wrong-code reset, alphanumeric and unclassified legacy erase-code fallbacks, and the short viewport. Added persistence assertions to the Windows integration test for numeric and text code metadata.
- Added localized keypad labels and progress descriptions in English, Russian, German, Spanish, French, and Portuguese.

## Verification

- `flutter analyze`: passed with no issues.
- `flutter test`: passed, 181 tests.
- `flutter test integration_test/lock_test.dart`: Android build and install succeeded; all integration tests were skipped because the file is gated to Windows. Persistence assertions therefore still need execution on Windows.
- `flutter gen-l10n`: completed. The existing configuration reports 102 untranslated messages in German, Spanish, French, and Portuguese; this change adds the new lock strings in all six supported ARB files.
- `git diff --check` and ARB JSON parsing: passed.
- No runtime screenshot or device interaction was performed for the new keypad.
