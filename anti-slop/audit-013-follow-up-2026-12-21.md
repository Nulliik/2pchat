# Follow-up: UI audit 013

Approved findings: 1, 2, and 4.

- **Finding 1 fixed:** moved the group-specific “Show message text” switch from the profile notification card into group settings. It retains its per-group notification preference, privacy explanation, and save-error feedback. The profile keeps its mute control.
- **Finding 2 fixed:** restored “Wallpaper” as a profile action for every active group. Members with `canInfo` change the shared group wallpaper; other members save an encrypted, device-local override. Removed the duplicate settings row.
- **Finding 3 unchanged:** the change log remains available through the existing overflow menu.
- **Finding 4 fixed:** explicitly set inner shared-content scroll views to use the `NestedScrollView` primary controller on desktop as well as mobile. The empty-state scroll view and member list also use the coordinated controller. The shared empty-state widget is used by personal-contact profiles too, so their empty tabs retain centered content while gaining the same controller behavior. Added tests for populated and empty shared tabs on Windows.

The wallpaper action stays beside the group identity because it is a profile-level appearance change. `Wrap` lets it reflow beside or below Invite at narrow widths. Members without permission to change shared group information can still personalize their own chat view, with the save action labeled “Only for me”. The message-preview preference stays in Settings with the other less-frequent options. Scroll coordination follows the profile's existing pinned-tab layout, and does not add motion beyond normal scrolling.

Design read: group profile and settings for members browsing shared content and managing a group, using 2PChat's existing theme and interaction patterns. ENERGY 2 / RHYTHM 2 / MOTION 1.

## Validation

- `flutter test`: all 145 tests passed.
- `flutter analyze`: passed with no issues.
- `flutter build apk --debug`: passed.
- `git diff --check`: passed.
- Focused desktop scroll tests cover populated and empty shared tabs. The populated case confirms that dragging the inner links list moves the profile header.
- Wallpaper widget test verifies that local-only save mode exposes the personal-save label and passes the chosen preset to its save callback. The Android integration scenario saves a shared preset, saves a personal preset through the local-only editor, verifies the group mark is unchanged, reloads the sealed wallpaper choice, then opens the group chat and checks that its wallpaper is displayed.
- The Android mobile UI integration scenario reaches its later fingerprint-dialog step, then fails in the installed `material_ui` dialog layout with `LayoutBuilder does not support returning intrinsic dimensions`. This step is outside the changed scope. The live group-engine test also remains unavailable because its Android runner cannot execute `go run ./cmd/engine-bot` on the device. No screenshot comparison was performed.

## Delivery gate

- **Hard gate: PASS for the changed scope.** No new assets, claims, destinations, animation, or copy were added. The moved controls retain accessible native Flutter controls, localized labels, theme styles, and existing empty/loading/error behavior. Narrow layouts use `Wrap` and an integration/widget test exercises the profile on a 320-pixel viewport elsewhere in the group flow.
- **Purpose gate: PASS.** The wallpaper action is available on every active group profile; existing group permissions determine whether it changes the shared wallpaper or only the current device. Tabs remain pinned so navigation stays available as the profile scrolls. Explicit primary controllers make inner content participate in the shared header scroll, including on desktop.
- **Liveliness: PASS for this existing interface change.** Dials and design read are recorded above; existing profile hierarchy and theme are retained. No decorative visual treatment or motion was introduced.
- **Craftsmanship: PASS for the approved findings.** Controls have real behavior, existing permission checks and notification persistence are preserved, and tests cover local wallpaper persistence/display plus populated and empty group tabs. The device integration run passed the changed wallpaper flow; a later unrelated fingerprint-dialog layout assertion still fails.
