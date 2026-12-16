import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../profile/user_profile.dart';
import 'file_transfer_files.dart';
import 'messenger_hub.dart';
import 'profile_avatar_crop.dart';

/// A contact's or this user's picture, or initials without one.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({
    super.key,
    required this.name,
    this.avatar,
    this.radius = 20,
  });

  final String name;
  final Uint8List? avatar;
  final double radius;

  @override
  Widget build(BuildContext context) {
    // The name is next to the picture; reading its first letter adds nothing.
    final initials = ExcludeSemantics(
      child: Text(
        name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase(),
      ),
    );
    final image = avatar;
    if (image == null) {
      final colors = Theme.of(context).colorScheme;
      final palette = [
        (colors.primaryContainer, colors.onPrimaryContainer),
        (colors.secondaryContainer, colors.onSecondaryContainer),
        (colors.tertiaryContainer, colors.onTertiaryContainer),
      ];
      final (background, foreground) =
          palette[name.trim().runes.fold<int>(
            0,
            (n, c) => (n * 31 + c) % palette.length,
          )];
      return CircleAvatar(
        radius: radius,
        backgroundColor: background,
        foregroundColor: foreground,
        child: initials,
      );
    }
    final pixels = (radius * 2 * MediaQuery.devicePixelRatioOf(context)).ceil();
    return CircleAvatar(
      radius: radius,
      child: ClipOval(
        // Decoded at the shown size, whatever size the sender claims.
        child: Image.memory(
          image,
          width: radius * 2,
          height: radius * 2,
          cacheWidth: pixels,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => initials,
        ),
      ),
    );
  }
}

/// Edits what contacts see. Nothing is shared until something is filled in.
class ProfileDialog extends StatefulWidget {
  const ProfileDialog({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<ProfileDialog> createState() => _ProfileDialogState();
}

class _ProfileDialogState extends State<ProfileDialog> {
  late UserProfile _profile = widget.hub.ownProfile;
  late final _name = TextEditingController(text: _profile.name);
  late final _about = TextEditingController(text: _profile.about);
  bool _busy = false;
  bool _failed = false;

  @override
  void dispose() {
    _name.dispose();
    _about.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick() async {
    final file = await chooseProfileImage();
    if (file == null) return;
    try {
      final source = await File(file.path).readAsBytes();
      if (!mounted) return;
      final cropped = await Navigator.of(context).push<Uint8List>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => ProfileAvatarCropPage(bytes: source),
        ),
      );
      if (cropped == null || !mounted) return;
      final avatar = await shrinkAvatar(cropped);
      if (avatar == null) throw const FormatException('image');
      if (mounted) {
        setState(() => _profile = _profile.copyWith(avatar: () => avatar));
      }
    } finally {
      await file.discard();
    }
  }

  Future<void> _save() async {
    await widget.hub.saveOwnProfile(
      _profile.copyWith(name: _name.text.trim(), about: _about.text.trim()),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      title: Text(strings.profileTitle),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              strings.profileHint,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            Center(
              child: ProfileAvatar(
                name: _name.text,
                avatar: _profile.avatar,
                radius: 44,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton.icon(
                  onPressed: _busy ? null : () => _run(_pick),
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: Text(strings.profilePicture),
                ),
                if (_profile.avatar != null)
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () => setState(
                            () => _profile = _profile.copyWith(
                              avatar: () => null,
                            ),
                          ),
                    icon: const Icon(Icons.person_remove_outlined),
                    label: Text(strings.profilePictureRemove),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: const ValueKey('profile-name'),
              controller: _name,
              maxLength: 48,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: strings.contactName,
                prefixIcon: const Icon(Icons.person_outline_rounded),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: const ValueKey('profile-about'),
              controller: _about,
              maxLength: 300,
              minLines: 2,
              maxLines: 4,
              decoration: InputDecoration(
                labelText: strings.profileAbout,
                prefixIcon: const Padding(
                  padding: EdgeInsets.only(bottom: 46),
                  child: Icon(Icons.notes_rounded),
                ),
                alignLabelWithHint: true,
              ),
            ),
            if (_failed) ...[
              const SizedBox(height: 8),
              Text(strings.profileError, style: TextStyle(color: colors.error)),
            ],
            if (_busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : () => _run(_save),
          icon: const Icon(Icons.check_rounded),
          label: Text(strings.profileSave),
        ),
      ],
    );
  }
}
