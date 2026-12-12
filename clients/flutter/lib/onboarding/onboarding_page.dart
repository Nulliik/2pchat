import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../l10n/app_localizations.dart';
import '../messenger/messenger_hub.dart';
import '../network/network_settings.dart';
import '../peer/peer_routes.dart';
import '../profile/preview_profile.dart';
import '../profile/user_profile.dart';
import '../messenger/file_transfer_files.dart';
import '../messenger/profile_avatar_crop.dart';
import '../messenger/profile_dialog.dart';

/// The introduction of a new profile: what the application is, where the key
/// lives, the name, the ways to connect, and whether others may find this
/// device by its address.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.hub, required this.onDone});

  final MessengerHub hub;
  final VoidCallback onDone;

  static Future<File> _mark(PreviewProfile profile) async =>
      File(path.join((await profile.directory()).path, 'introduced'));

  /// Whether [profile] was not introduced yet. Erasing the profile removes the
  /// mark with everything else.
  static Future<bool> needed(PreviewProfile profile) async =>
      !await (await _mark(profile)).exists();

  static Future<void> markDone(PreviewProfile profile) async =>
      (await _mark(profile)).writeAsString('1');

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  static const _pages = 5;
  static const _namePage = 2;
  static const _routesPage = 3;

  final _pager = PageController();
  late final _name = TextEditingController(text: widget.hub.ownProfile.name);
  late Uint8List? _avatar = widget.hub.ownProfile.avatar;
  String? _profileError;
  int _page = 0;
  bool _discoverable = true;
  bool _busy = false;
  late bool _direct = widget.hub.network.mode.allows(PeerRoute.direct);
  late bool _mesh = _on(PeerRoute.yggdrasil, true);
  late bool _tor = _on(PeerRoute.tor, false);

  /// Whether [route] runs; [fresh] if it does not run yet but nothing stops it.
  bool _on(PeerRoute route, bool fresh) =>
      widget.hub.routeStatus(route) != null ||
      fresh && widget.hub.network.mode.allows(route);

  bool get _anyRoute => _direct || _mesh || _tor;

  @override
  void dispose() {
    _pager.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _go(int page) async {
    FocusScope.of(context).unfocus();
    if (_page == _namePage && page > _page && !_profileReady) {
      setState(
        () => _profileError = AppLocalizations.of(context).profileRequired,
      );
      return;
    }
    if (_page == _namePage && page > _page) {
      try {
        await _saveName();
      } catch (_) {
        if (mounted) {
          setState(
            () => _profileError = AppLocalizations.of(context).profileError,
          );
        }
        return;
      }
    }
    // Yggdrasil starts while the rest is read.
    if (_page <= _routesPage && page > _routesPage) await _applyRoutes();
    if (!mounted) return;
    setState(() => _page = page);
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce) {
      _pager.jumpToPage(page);
    } else {
      await _pager.animateToPage(
        page,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    }
  }

  bool get _profileReady => _name.text.trim().isNotEmpty;

  Future<void> _pickAvatar() async {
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
      setState(() {
        _avatar = avatar;
        _profileError = null;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _profileError = AppLocalizations.of(context).profileError,
        );
      }
    } finally {
      await file.discard();
    }
  }

  Future<void> _saveName() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    await widget.hub.saveOwnProfile(
      widget.hub.ownProfile.copyWith(name: name, avatar: () => _avatar),
    );
  }

  /// Allows direct connections or not, and starts or stops Yggdrasil and Tor
  /// as chosen. Starting goes on in the background.
  Future<void> _applyRoutes() async {
    final hub = widget.hub;
    try {
      final mode = _direct ? NetworkMode.any : NetworkMode.overlays;
      if (hub.network.mode != mode) await hub.setNetworkMode(mode);
      for (final (route, on) in [
        (PeerRoute.yggdrasil, _mesh),
        (PeerRoute.tor, _tor),
      ]) {
        final running = hub.routeStatus(route) != null;
        if (on && !running) {
          unawaited(hub.startRoute(route).catchError((Object _) {}));
        } else if (!on && running) {
          await hub.stopRoute(route);
        }
      }
    } catch (_) {
      // The network settings can change them later.
    }
  }

  Future<void> _finish() async {
    if (!_profileReady) {
      setState(
        () => _profileError = AppLocalizations.of(context).profileRequired,
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await _saveName();
      if (!mounted) return;
      await _applyRoutes();
      await widget.hub.setDiscoverable(_discoverable);
      await OnboardingPage.markDone(widget.hub.profile);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _profileError = AppLocalizations.of(context).profileError;
        });
      }
      return;
    }
    if (mounted) widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final last = _page == _pages - 1;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxHeight < 640;
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: EdgeInsets.all(compact ? 12 : 24),
                  child: Column(
                    children: [
                      SizedBox(height: compact ? 8 : 24),
                      Expanded(
                        child: PageView(
                          controller: _pager,
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            _Step(
                              icon: Icons.hub_outlined,
                              title: strings.onboardingWelcomeTitle,
                              text: strings.onboardingWelcomeText,
                            ),
                            _Step(
                              icon: Icons.key_rounded,
                              title: strings.onboardingKeysTitle,
                              text: strings.onboardingKeysText,
                            ),
                            _Step(
                              icon: Icons.badge_outlined,
                              title: strings.onboardingNameTitle,
                              text: strings.onboardingNameText,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  TextField(
                                    key: const ValueKey('onboarding-name'),
                                    controller: _name,
                                    maxLength: 48,
                                    textInputAction: TextInputAction.next,
                                    decoration: InputDecoration(
                                      labelText: strings.contactName,
                                    ),
                                    onChanged: (_) => setState(() {
                                      _profileError = null;
                                    }),
                                    onSubmitted: (_) => _go(_page + 1),
                                  ),
                                  if (_profileError != null) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      _profileError!,
                                      style: TextStyle(
                                        color: theme.colorScheme.error,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  ProfileAvatar(
                                    name: _name.text,
                                    avatar: _avatar,
                                    radius: 40,
                                  ),
                                  const SizedBox(height: 8),
                                  OutlinedButton.icon(
                                    key: const ValueKey('onboarding-avatar'),
                                    onPressed: _busy ? null : _pickAvatar,
                                    icon: const Icon(
                                      Icons.add_a_photo_outlined,
                                    ),
                                    label: Text(
                                      _avatar == null
                                          ? strings.profilePicture
                                          : strings.profilePictureChange,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                ],
                              ),
                            ),
                            _Step(
                              icon: Icons.lan_outlined,
                              title: strings.onboardingRoutesTitle,
                              text: strings.onboardingRoutesText,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _route(
                                    'direct',
                                    strings.onboardingRouteDirect,
                                    strings.onboardingRouteDirectHint,
                                    _direct,
                                    (on) => _direct = on,
                                  ),
                                  _route(
                                    'mesh',
                                    'Yggdrasil',
                                    strings.onboardingRouteMeshHint,
                                    _mesh,
                                    (on) => _mesh = on,
                                  ),
                                  _route(
                                    'tor',
                                    'Tor',
                                    strings.onboardingRouteTorHint,
                                    _tor,
                                    (on) => _tor = on,
                                  ),
                                  if (!_anyRoute)
                                    Text(
                                      strings.onboardingRoutesNone,
                                      style: TextStyle(
                                        color: theme.colorScheme.error,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            _Step(
                              icon: Icons.person_search_rounded,
                              title: strings.onboardingFindTitle,
                              text: strings.onboardingFindText,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    strings.onboardingProfileReview,
                                    style: theme.textTheme.titleMedium,
                                  ),
                                  const SizedBox(height: 12),
                                  Row(
                                    children: [
                                      ProfileAvatar(
                                        name: _name.text,
                                        avatar: _avatar,
                                        radius: 28,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          _name.text.trim(),
                                          style: theme.textTheme.titleMedium,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Text(strings.onboardingProfileLocal),
                                  Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: TextButton.icon(
                                      key: const ValueKey(
                                        'onboarding-edit-profile',
                                      ),
                                      onPressed: _busy
                                          ? null
                                          : () => _go(_namePage),
                                      icon: const Icon(Icons.edit_outlined),
                                      label: Text(
                                        strings.onboardingProfileEdit,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  if (_address() case final address?)
                                    ListTile(
                                      contentPadding: EdgeInsets.zero,
                                      title: Text(strings.myAddress),
                                      subtitle: SelectableText(address),
                                    )
                                  else
                                    Text(strings.myAddressNoName),
                                  SwitchListTile(
                                    key: const ValueKey(
                                      'onboarding-discoverable',
                                    ),
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(strings.discoverableTitle),
                                    subtitle: Text(strings.discoverableHint),
                                    value: _discoverable,
                                    onChanged: (on) =>
                                        setState(() => _discoverable = on),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              key: const ValueKey('onboarding-progress'),
                              liveRegion: true,
                              label: strings.onboardingStep(_page + 1, _pages),
                              child: Text(
                                strings.onboardingStep(_page + 1, _pages),
                                style: theme.textTheme.labelLarge,
                              ),
                            ),
                          ),
                          if (_page > 0)
                            TextButton(
                              key: const ValueKey('onboarding-back'),
                              onPressed: _busy ? null : () => _go(_page - 1),
                              child: Text(strings.onboardingBack),
                            ),
                          const SizedBox(width: 8),
                          FilledButton(
                            key: const ValueKey('onboarding-next'),
                            onPressed:
                                _busy || _page == _routesPage && !_anyRoute
                                ? null
                                : last
                                ? _finish
                                : () => _go(_page + 1),
                            child: Text(
                              last
                                  ? strings.onboardingStart
                                  : strings.onboardingNext,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _route(
    String key,
    String title,
    String hint,
    bool value,
    void Function(bool on) set,
  ) => SwitchListTile(
    key: ValueKey('onboarding-route-$key'),
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: Text(hint),
    value: value,
    onChanged: (on) => setState(() => set(on)),
  );

  String? _address() {
    final name = _name.text.trim();
    final code = widget.hub.engine.searchCode;
    return name.isEmpty || code.isEmpty ? null : '$name#$code';
  }
}

class _Step extends StatelessWidget {
  const _Step({
    required this.icon,
    required this.title,
    required this.text,
    this.child,
  });

  final IconData icon;
  final String title;
  final String text;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final compact = MediaQuery.sizeOf(context).height < 650;
    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(vertical: compact ? 8 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(icon, size: compact ? 36 : 56, color: theme.colorScheme.primary),
          SizedBox(height: compact ? 10 : 24),
          Text(
            title,
            style: compact
                ? theme.textTheme.titleLarge
                : theme.textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Text(
            text,
            style: compact
                ? theme.textTheme.bodyMedium
                : theme.textTheme.bodyLarge,
            textAlign: TextAlign.center,
          ),
          if (child case final child?) ...[const SizedBox(height: 24), child],
        ],
      ),
    );
  }
}
