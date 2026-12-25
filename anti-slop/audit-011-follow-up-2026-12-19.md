# Follow-up: UI audit 011

Approved finding: 1 only.

- **Finding 1 fixed:** narrow conversation lists now have a keyboard-accessible “Personal / Groups” selector. Personal chats and contact requests appear in the Personal tab; group chats and invitations appear in Groups. Selected fill, text, and outline use the active theme, and both tab targets are at least 50 logical pixels high. Wide split-view keeps its existing personal and group sections.
- The empty Groups tab offers the existing new-group action when its callback is available, shows a localized empty message when groups are enabled without that callback, and uses the existing groups-off explanation when groups are disabled. Empty Personal retains the existing chat discovery state.
- **Finding 2 addressed in a later follow-up:** narrow-screen group conversations now use individually outlined, more spacious rows with larger avatars and stronger titles. Wide split-view retains compact rows. The network summary in finding 3 remains unchanged.

Layout rationale: the selector lets phone users focus on one conversation type, while wide split-view already shows both types together and benefits from keeping that arrangement.

Design read: mobile chat inbox navigation for people scanning conversations, using the app's existing theme and the supplied two-category selector reference. ENERGY 2 / RHYTHM 1 / MOTION 1. The selected fill identifies the active list; the control stays static because switching views does not need motion.

Validation: `flutter analyze`, `flutter test` (126 tests passed), `flutter build apk --debug`, the focused mobile inbox tests, and `git diff --check` passed. Widget coverage switches between tabs, confirms invitations stay under Groups, checks enabled and disabled empty states, and verifies the wide split-view remains unchanged. Text and selected-state contrast were checked against all four accent colors in light and dark themes. No device screenshot comparison was performed. The unrelated uncommitted sticker changes in `group_page.dart` and `sticker_message.dart` were preserved. `flutter gen-l10n` reports 105 untranslated messages for each of German, Spanish, French, and Portuguese; the two new labels have translations in all six ARB files.

Swipe follow-up: swiping horizontally in the mobile list changes tabs in both directions. A vertical gesture leaves the selected tab unchanged and remains available to the list scroll view. Swipe threshold is 48 logical pixels, with a 300 logical pixels/second velocity fallback for short flicks. Direction follows the reading order in RTL locales.

Group-row follow-up: mobile group rows use a theme-aware outline and surface, taller spacing, 25-pixel avatars, and a semibold title. Unread rows retain stronger surface emphasis. Wide-view group rows keep the compact 20-pixel avatar and no individual outline. Conversation content and group status continue to come from real group data.
