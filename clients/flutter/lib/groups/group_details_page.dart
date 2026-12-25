import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../messenger/file_transfer_files.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/profile_dialog.dart';
import '../messenger/shared_items.dart';
import '../peer/peer_notifications.dart';
import '../profile/user_profile.dart';
import '../wallpaper/chat_wallpapers.dart';
import '../wallpaper/wallpaper_page.dart';
import 'group_dialogs.dart';
import 'group_models.dart';
import 'group_page.dart';
import 'group_person.dart';
import 'group_shared.dart';
import 'group_successor.dart';
import 'group_text.dart';
import 'groups.dart';

/// Members, settings and changes of a group. Returns a [GroupDetailsResult].
class GroupDetailsPage extends StatefulWidget {
  const GroupDetailsPage({
    super.key,
    required this.hub,
    required this.group,
    this.notifications,
  });

  final MessengerHub hub;
  final String group;
  final PeerNotifications? notifications;

  @override
  State<GroupDetailsPage> createState() => _GroupDetailsPageState();
}

class _GroupDetailsPageState extends State<GroupDetailsPage> {
  Groups get _groups => widget.hub.groups;
  StreamSubscription<String>? _changes;
  GroupDetails? _details;
  bool _busy = false;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _changes = _groups.changed
        .where((group) => group == widget.group || group.isEmpty)
        .listen((_) => unawaited(_load()));
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted && _details == null && _loadFailed) {
      setState(() => _loadFailed = false);
    }
    try {
      final details = await _groups.details(widget.group);
      if (mounted) {
        setState(() {
          _details = details;
          _loadFailed = false;
        });
      }
    } catch (_) {
      if (mounted && _details == null) setState(() => _loadFailed = true);
    }
  }

  /// Runs an action. Someone who is not the owner only asks for it.
  Future<bool> _run(
    String action,
    Map<String, Object?> args, {
    bool asks = false,
  }) async {
    setState(() => _busy = true);
    final done = await runGroupAction(
      context,
      _groups,
      widget.group,
      action,
      args,
      asks: asks && !(_details?.isOwner ?? true),
    );
    if (mounted) setState(() => _busy = false);
    return done;
  }

  Future<void> _invite() async {
    final details = _details!;
    final people = await chooseGroupContacts(
      context,
      widget.hub,
      without: {for (final person in details.people) person.fingerprint},
    );
    if (people == null || !mounted) return;
    await _run('invite', {
      'people': [
        for (final person in people)
          {'fingerprint': person.fingerprint, 'name': person.name},
      ],
    }, asks: true);
  }

  Future<void> _edit() async {
    final details = _details!;
    final result = await showDialog<({String title, String about})>(
      context: context,
      builder: (_) =>
          _InfoDialog(title: details.row.title, about: details.about),
    );
    if (result == null || !mounted) return;
    await _run('update', {
      'title': result.title,
      'about': result.about,
    }, asks: true);
  }

  Future<void> _picture() async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = await chooseFile();
      if (file == null) return;
      try {
        final avatar = await shrinkAvatar(await File(file.path).readAsBytes());
        if (avatar == null) throw const FormatException('image');
        if (mounted) {
          await _run('update', {'avatar': base64Of(avatar)}, asks: true);
        }
      } finally {
        await file.discard();
      }
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.profileError)));
    }
  }

  Future<void> _wallpaper() async {
    final details = _details!;
    final shared = details.canInfo;
    final wallpaperPeer = ChatWallpapers.groupKey(widget.group);
    await widget.hub.wallpapers.loadOne(wallpaperPeer);
    if (!mounted) return;
    final local = widget.hub.wallpapers.of(wallpaperPeer);
    final current = !shared && local.own
        ? local
        : ChatWallpaper(
            meta: details.wallpaper,
            dim: details.dim,
            blur: details.blur,
          );
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => WallpaperPage(
          wallpapers: widget.hub.wallpapers,
          peer: wallpaperPeer,
          initial: current,
          localOnly: !shared,
          picture: !shared && local.own && local.meta.isNotEmpty
              ? widget.hub.wallpapers.picture(wallpaperPeer)
              : current.meta.isEmpty
              ? Future.value()
              : _groups.picture(widget.group, current.meta, wallpaper: true),
          apply: ({png, required dim, required blur}) async {
            if (!shared) {
              final localPng =
                  png ??
                  (current.meta.isEmpty
                      ? Uint8List(0)
                      : local.own
                      ? await widget.hub.wallpapers.picture(wallpaperPeer)
                      : await _groups.picture(
                          widget.group,
                          current.meta,
                          wallpaper: true,
                        ));
              await widget.hub.wallpapers.setLocal(
                wallpaperPeer,
                png: localPng,
                dim: dim,
                blur: blur,
              );
              return;
            }
            String? data;
            if (png != null) {
              data = png.isEmpty
                  ? ''
                  : base64Of(
                      await widget.hub.engine.encodePicture(
                        png,
                        PictureFormat.wallpaper,
                      ),
                    );
            }
            if (data == null) {
              final now = await _groups.picture(
                widget.group,
                details.wallpaper,
                wallpaper: true,
              );
              data = now == null ? '' : base64Of(now);
            }
            await _groups.run(widget.group, 'update', {
              'wallpaper': data,
              'dim': dim,
              'blur': blur,
            });
            await widget.hub.wallpapers.forget(wallpaperPeer);
          },
        ),
      ),
    );
  }

  Future<void> _leave() async {
    final strings = AppLocalizations.of(context);
    final details = _details!;
    final open = details.row.open;
    if (details.isOwner && open && details.people.length > 1) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.groupLeaveOwner)));
      return;
    }
    final frozen = details.row.state == GroupState.frozen;
    final sure = await askGroup(
      context,
      title: open ? strings.groupLeave : strings.groupGone,
      text: [
        open && !frozen ? strings.groupLeaveHint : strings.groupGoneHint,
        if (details.tor) strings.groupLeaveTor,
      ].join('\n\n'),
    );
    if (!sure || !mounted) return;
    if (await _run(open && !frozen ? 'leave' : 'gone', const {})) {
      await _groups.refresh().catchError((Object _) {});
      _close(const GroupIsGone());
    }
  }

  Future<void> _end() async {
    final strings = AppLocalizations.of(context);
    final sure = await askGroup(
      context,
      title: strings.groupEnd,
      text: strings.groupEndHint,
    );
    if (!sure || !mounted) return;
    if (await _run('resign', const {})) {
      await _groups.refresh().catchError((Object _) {});
      _close(const GroupIsGone());
    }
  }

  void _close(GroupDetailsResult result) {
    if (mounted) Navigator.pop<GroupDetailsResult>(context, result);
  }

  void _settings() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _GroupSettingsPage(
        hub: widget.hub,
        group: widget.group,
        initial: _details!,
        notifications: widget.notifications,
        onPicture: _picture,
        onConnections: _connections,
        onAdminsOnly: (on) async {
          await _run('update', {'adminsOnly': on}, asks: true);
        },
        onTorOnly: _torOnly,
        onSuccessor: _successor,
      ),
    ),
  );

  Future<void> _successor() async {
    final chosen = await chooseSuccessor(context, _groups, _details!);
    if (chosen == null || !mounted) return;
    await _run('successor', {'peer': chosen.peer, 'days': chosen.days});
  }

  Future<void> _claim() async {
    final strings = AppLocalizations.of(context);
    final sure = await askGroup(
      context,
      title: strings.groupClaim,
      text: strings.groupClaimHint,
    );
    if (sure && mounted) await _run('claim', const {});
  }

  /// Where the owner is lost, or the group frozen, people go on in another one.
  Future<void> _again() async {
    final details = _details!;
    final group = await showNewGroup(
      context,
      widget.hub,
      title: details.row.title,
      about: details.about,
      people: {
        for (final person in details.people)
          if (!person.me) person.fingerprint,
      },
    );
    if (group != null) _close(OpenGroup(group));
  }

  Future<void> _forget() async {
    final strings = AppLocalizations.of(context);
    final sure = await askGroup(
      context,
      title: strings.contactClear,
      text: strings.contactClearHint,
    );
    if (sure && mounted) await _run('forget', const {});
  }

  Future<void> _torOnly() async {
    final strings = AppLocalizations.of(context);
    final sure = await askGroup(
      context,
      title: strings.groupTorOnly,
      text: strings.groupTorOnlyHint,
    );
    if (sure && mounted) await _run('update', {'torOnly': true}, asks: true);
  }

  Future<void> _connections() async {
    final details = _details!;
    var tor = details.tor;
    final strings = AppLocalizations.of(context);
    final chosen = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          scrollable: true,
          content: GroupConnections(
            tor: tor,
            allowed: _groups.torAllowed,
            onChanged: (value) => setState(() => tor = value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(strings.cancel),
            ),
            FilledButton(
              key: const ValueKey('group-connections-save'),
              onPressed: () =>
                  Navigator.pop(context, tor && _groups.torAllowed),
              child: Text(strings.profileSave),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || chosen == details.tor || !mounted) return;
    if (await _run('tor', {'on': chosen}) && !chosen && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.groupLeaveTor)));
    }
  }

  Future<void> _person(GroupPerson person) async {
    final result = await showGroupPerson(
      context,
      hub: widget.hub,
      group: widget.group,
      fingerprint: person.fingerprint,
      name: person.name,
    );
    if (result != null) _close(result);
  }

  Future<void> _log() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _LogPage(groups: _groups, group: widget.group),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final details = _details;
    if (details == null) {
      return Scaffold(
        appBar: AppBar(title: Text(strings.groupInfo)),
        body: Center(
          child: _loadFailed
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(strings.groupActionError),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(strings.retry),
                    ),
                  ],
                )
              : const CircularProgressIndicator(),
        ),
      );
    }
    final active = details.row.state == GroupState.active;
    final running = details.row.open;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        actions: [
          if (active && details.canInfo)
            IconButton(
              key: const ValueKey('group-edit'),
              tooltip: strings.messageEdit,
              onPressed: _busy ? null : _edit,
              icon: const Icon(Icons.edit_outlined),
            ),
          PopupMenuButton<String>(
            key: const ValueKey('group-more-actions'),
            tooltip: strings.groupMoreActions,
            enabled: !_busy,
            onSelected: (action) {
              switch (action) {
                case 'log':
                  unawaited(_log());
                case 'again':
                  unawaited(_again());
                case 'forget':
                  unawaited(_forget());
                case 'leave':
                  unawaited(_leave());
                case 'end':
                  unawaited(_end());
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                key: const ValueKey('group-log'),
                value: 'log',
                child: _ActionMenuLabel(
                  icon: Icons.history_rounded,
                  label: strings.groupLog,
                ),
              ),
              if (!(active && details.isOwner))
                PopupMenuItem(
                  key: const ValueKey('group-again'),
                  value: 'again',
                  child: _ActionMenuLabel(
                    icon: Icons.group_add_outlined,
                    label: strings.groupAgain,
                  ),
                ),
              PopupMenuItem(
                value: 'forget',
                child: _ActionMenuLabel(
                  icon: Icons.cleaning_services_outlined,
                  label: strings.contactClear,
                ),
              ),
              PopupMenuItem(
                key: const ValueKey('group-leave'),
                value: 'leave',
                child: _ActionMenuLabel(
                  icon: Icons.logout_rounded,
                  label: running ? strings.groupLeave : strings.groupGone,
                ),
              ),
              if (active && details.isOwner)
                PopupMenuItem(
                  key: const ValueKey('group-end'),
                  value: 'end',
                  child: _ActionMenuLabel(
                    icon: Icons.delete_forever_outlined,
                    label: strings.groupEnd,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
            ],
            icon: const Icon(Icons.more_vert_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: DefaultTabController(
          length: SharedKind.values.length + 1,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: NestedScrollView(
                headerSliverBuilder: (context, _) => [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Column(
                        children: [
                          _GroupProfileHeader(
                            groups: _groups,
                            details: details,
                          ),
                          if (details.successor case final successor?)
                            SuccessorNote(
                              successor: successor,
                              name: _groups.nameOf(
                                successor.fingerprint,
                                successor.name,
                              ),
                              onClaim: _busy ? null : _claim,
                            ),
                          const SizedBox(height: 16),
                          _GroupActions(
                            children: [
                              if (active && details.canInvite)
                                _GroupAction(
                                  key: const ValueKey('group-add'),
                                  icon: Icons.person_add_alt_rounded,
                                  label: strings.groupInvite,
                                  onTap: _busy ? null : _invite,
                                ),
                              _GroupAction(
                                key: const ValueKey('group-mute'),
                                icon: details.row.muted
                                    ? Icons.notifications_off_outlined
                                    : Icons.notifications_outlined,
                                label: strings.groupSound,
                                tooltip: details.row.muted
                                    ? strings.contactUnmute
                                    : strings.contactMute,
                                toggled: !details.row.muted,
                                onTap: _busy
                                    ? null
                                    : () => _run('mute', {
                                        'on': !details.row.muted,
                                      }),
                              ),
                              if (active)
                                _GroupAction(
                                  key: const ValueKey('group-wallpaper'),
                                  icon: Icons.wallpaper_outlined,
                                  label: strings.wallpaper,
                                  onTap: _busy ? null : _wallpaper,
                                ),
                              _GroupAction(
                                key: const ValueKey('group-open-settings'),
                                icon: Icons.settings_outlined,
                                label: strings.settings,
                                onTap: _busy ? null : _settings,
                              ),
                            ],
                          ),
                          if (details.about.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            _GroupAbout(about: details.about),
                          ],
                        ],
                      ),
                    ),
                  ),
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _GroupTabsDelegate(
                      color: Theme.of(context).colorScheme.surface,
                      tabBar: TabBar(
                        isScrollable: true,
                        tabAlignment: TabAlignment.start,
                        tabs: [
                          Tab(
                            key: const ValueKey('group-tab-people'),
                            text: strings.groupPeople,
                          ),
                          Tab(
                            key: const ValueKey('group-tab-media'),
                            text: strings.sharedMedia,
                          ),
                          Tab(
                            key: const ValueKey('group-tab-files'),
                            text: strings.sharedFiles,
                          ),
                          Tab(
                            key: const ValueKey('group-tab-links'),
                            text: strings.sharedLinks,
                          ),
                          Tab(
                            key: const ValueKey('group-tab-voice'),
                            text: strings.sharedVoice,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                body: TabBarView(
                  children: [
                    _GroupPeopleList(
                      hub: widget.hub,
                      people: details.people,
                      busy: _busy,
                      onPerson: _person,
                    ),
                    for (final kind in SharedKind.values)
                      GroupSharedList(
                        key: ValueKey('group-shared-${kind.name}'),
                        groups: _groups,
                        group: widget.group,
                        kind: kind,
                        onSelect: (event) => _close(OpenPost(event)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GroupProfileHeader extends StatelessWidget {
  const _GroupProfileHeader({required this.groups, required this.details});

  final Groups groups;
  final GroupDetails details;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      children: [
        GroupAvatar(groups: groups, row: details.row, radius: 48),
        const SizedBox(height: 12),
        Text(
          key: const ValueKey('group-profile-title'),
          details.row.title,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          strings.groupMembers(details.row.members),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (details.waiting > 0) ...[
          const SizedBox(height: 4),
          Text(
            strings.groupWaiting(details.waiting),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}

/// Buttons of equal width in one row, or in two columns where labels would
/// not fit.
class _GroupActions extends StatelessWidget {
  const _GroupActions({required this.children});

  static const _gap = 6.0;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final least = MediaQuery.textScalerOf(context).scale(68);
      final fits =
          (constraints.maxWidth + _gap) / (least + _gap) >= children.length;
      final columns = fits ? children.length : 2;
      return Column(
        children: [
          for (var start = 0; start < children.length; start += columns) ...[
            if (start > 0) const SizedBox(height: _gap),
            Row(
              children: [
                for (final (index, child)
                    in children.skip(start).take(columns).indexed) ...[
                  if (index > 0) const SizedBox(width: _gap),
                  Expanded(child: child),
                ],
              ],
            ),
          ],
        ],
      );
    },
  );
}

class _GroupAction extends StatelessWidget {
  const _GroupAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.tooltip,
    this.toggled,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool? toggled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      enabled: onTap != null,
      toggled: toggled,
      child: Tooltip(
        message: tooltip ?? label,
        excludeFromSemantics: true,
        child: Material(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
              child: Column(
                children: [
                  Icon(icon, color: colors.primary),
                  const SizedBox(height: 4),
                  // One height, also for a label that is scaled down.
                  SizedBox(
                    height: MediaQuery.textScalerOf(context).scale(18),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: theme.textTheme.labelMedium,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The description. A long one is cut until it is opened.
class _GroupAbout extends StatefulWidget {
  const _GroupAbout({required this.about});

  final String about;

  @override
  State<_GroupAbout> createState() => _GroupAboutState();
}

class _GroupAboutState extends State<_GroupAbout> {
  static const _lines = 4;

  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyLarge;
    return Card(
      key: const ValueKey('group-about'),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final painter = TextPainter(
            text: TextSpan(text: widget.about, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: _lines,
          )..layout(maxWidth: constraints.maxWidth - 32);
          final long = painter.didExceedMaxLines;
          painter.dispose();
          return InkWell(
            onTap: long ? () => setState(() => _open = !_open) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (long && !_open)
                    Text(
                      widget.about,
                      maxLines: _lines,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    )
                  else
                    SelectableText(widget.about, style: style),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          strings.groupAbout,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (long)
                        Icon(
                          _open
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _GroupTabsDelegate extends SliverPersistentHeaderDelegate {
  const _GroupTabsDelegate({required this.color, required this.tabBar});

  final Color color;
  final TabBar tabBar;

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => Material(color: color, child: tabBar);

  @override
  bool shouldRebuild(covariant _GroupTabsDelegate oldDelegate) =>
      color != oldDelegate.color || tabBar != oldDelegate.tabBar;
}

class _GroupPeopleList extends StatelessWidget {
  const _GroupPeopleList({
    required this.hub,
    required this.people,
    required this.busy,
    required this.onPerson,
  });

  final MessengerHub hub;
  final List<GroupPerson> people;
  final bool busy;
  final ValueChanged<GroupPerson> onPerson;

  @override
  Widget build(BuildContext context) => ListView.builder(
    primary: true,
    padding: const EdgeInsets.symmetric(vertical: 8),
    itemCount: people.length,
    itemBuilder: (context, index) {
      final person = people[index];
      return _PersonRow(
        hub: hub,
        person: person,
        onTap: busy || person.me ? null : () => onPerson(person),
      );
    },
  );
}

class _GroupSettingsPage extends StatefulWidget {
  const _GroupSettingsPage({
    required this.hub,
    required this.group,
    required this.initial,
    required this.notifications,
    required this.onPicture,
    required this.onConnections,
    required this.onAdminsOnly,
    required this.onTorOnly,
    required this.onSuccessor,
  });

  final MessengerHub hub;
  final String group;
  final GroupDetails initial;
  final PeerNotifications? notifications;
  final Future<void> Function() onPicture;
  final Future<void> Function() onConnections;
  final Future<void> Function(bool) onAdminsOnly;
  final Future<void> Function() onTorOnly;
  final Future<void> Function() onSuccessor;

  @override
  State<_GroupSettingsPage> createState() => _GroupSettingsPageState();
}

class _GroupSettingsPageState extends State<_GroupSettingsPage> {
  GroupDetails? _details;
  bool _busy = false;

  Groups get _groups => widget.hub.groups;

  @override
  void initState() {
    super.initState();
    _details = widget.initial;
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final details = await _groups.details(widget.group);
      if (mounted) setState(() => _details = details);
    } catch (_) {
      // Keep the last loaded settings visible if a refresh fails.
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).groupActionError),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final details = _details;
    if (details == null) {
      return Scaffold(
        appBar: AppBar(title: Text(strings.settings)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final active = details.row.state == GroupState.active;
    return Scaffold(
      appBar: AppBar(title: Text(strings.settings)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  if (active && details.canInfo) ...[
                    ListTile(
                      key: const ValueKey('group-settings-picture'),
                      leading: const Icon(Icons.image_outlined),
                      title: Text(strings.profilePicture),
                      onTap: _busy ? null : () => _perform(widget.onPicture),
                    ),
                  ],
                  if (active)
                    ListTile(
                      key: const ValueKey('group-settings-connections'),
                      leading: const Icon(Icons.hub_outlined),
                      title: Text(strings.groupConnections),
                      subtitle: Text(
                        details.tor
                            ? strings.groupViaTor
                            : strings.groupViaContacts,
                      ),
                      onTap: _busy
                          ? null
                          : () => _perform(widget.onConnections),
                    ),
                  if (active && (details.isOwner || details.successor != null))
                    ListTile(
                      key: const ValueKey('group-settings-successor'),
                      leading: const Icon(Icons.person_add_alt_1_outlined),
                      title: Text(strings.groupSuccessor),
                      subtitle: Text(switch (details.successor) {
                        null => strings.groupSuccessorNone,
                        final successor =>
                          '${_groups.nameOf(successor.fingerprint, successor.name)}'
                              ' · ${strings.groupSuccessorDays(successor.days)}',
                      }),
                      onTap: _busy || !details.isOwner
                          ? null
                          : () => _perform(widget.onSuccessor),
                    ),
                  if (active && details.canInfo) ...[
                    SwitchListTile(
                      key: const ValueKey('group-settings-admins-only'),
                      value: details.adminsOnly,
                      title: Text(strings.groupAdminsOnly),
                      onChanged: _busy
                          ? null
                          : (on) => _perform(() => widget.onAdminsOnly(on)),
                    ),
                    SwitchListTile(
                      key: const ValueKey('group-settings-tor-only'),
                      value: details.torOnly,
                      title: Text(strings.groupTorOnly),
                      onChanged: _busy || details.torOnly
                          ? null
                          : (_) => _perform(widget.onTorOnly),
                    ),
                  ] else if (details.torOnly)
                    ListTile(
                      leading: const Icon(Icons.shield_outlined),
                      title: Text(strings.groupTorOnly),
                    ),
                  ListenableBuilder(
                    listenable: _groups,
                    builder: (context, _) => SwitchListTile(
                      key: const ValueKey('group-settings-receipts'),
                      value: _groups.receipts,
                      title: Text(strings.groupReceipts),
                      onChanged: _busy
                          ? null
                          : (on) => _perform(() => _groups.setReceipts(on)),
                    ),
                  ),
                  if (widget.notifications case final notifications?)
                    ListenableBuilder(
                      listenable: notifications,
                      builder: (context, _) => SwitchListTile(
                        key: const ValueKey(
                          'group-settings-notification-preview',
                        ),
                        value: notifications.showMessageTextFor(
                          PeerNotifications.groupConversation(widget.group),
                        ),
                        title: Text(strings.notificationShowText),
                        subtitle: Text(strings.notificationPrivacyHint),
                        onChanged: (show) async {
                          try {
                            await notifications.setShowMessageTextFor(
                              PeerNotifications.groupConversation(widget.group),
                              show,
                            );
                          } catch (_) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  strings.notificationSettingsError,
                                ),
                              ),
                            );
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionMenuLabel extends StatelessWidget {
  const _ActionMenuLabel({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, color: color),
      const SizedBox(width: 12),
      Flexible(
        child: Text(label, style: TextStyle(color: color)),
      ),
    ],
  );
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.hub,
    required this.person,
    required this.onTap,
  });

  final MessengerHub hub;
  final GroupPerson person;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final name = hub.groups.nameOf(person.fingerprint, person.name);
    final thread = hub.thread(person.fingerprint);
    return ListTile(
      key: ValueKey('person-${person.fingerprint}'),
      leading: ProfileAvatar(
        name: name,
        avatar: thread == null || !thread.saved ? null : thread.profile.avatar,
      ),
      title: Text(name),
      subtitle: Text(
        [
          person.invited
              ? strings.groupInvited
              : groupRoleText(strings, person.role),
          if (person.restricted) strings.groupRestricted,
          if (person.suspect) strings.groupSuspect,
        ].join(' · '),
        style: person.suspect
            ? TextStyle(color: Theme.of(context).colorScheme.error)
            : null,
      ),
      onTap: onTap,
    );
  }
}

class _InfoDialog extends StatefulWidget {
  const _InfoDialog({required this.title, required this.about});

  final String title;
  final String about;

  @override
  State<_InfoDialog> createState() => _InfoDialogState();
}

class _InfoDialogState extends State<_InfoDialog> {
  late final _title = TextEditingController(text: widget.title);
  late final _about = TextEditingController(text: widget.about);

  @override
  void dispose() {
    _title.dispose();
    _about.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.groupInfo),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: const ValueKey('group-name'),
              controller: _title,
              maxLength: 80,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: strings.groupName,
                prefixIcon: const Icon(Icons.group_outlined),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: const ValueKey('group-about'),
              controller: _about,
              maxLength: 1000,
              minLines: 2,
              maxLines: 5,
              decoration: InputDecoration(
                labelText: strings.groupAbout,
                prefixIcon: const Padding(
                  padding: EdgeInsets.only(bottom: 46),
                  child: Icon(Icons.notes_rounded),
                ),
                alignLabelWithHint: true,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('group-info-save'),
          onPressed: _title.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, (
                  title: _title.text.trim(),
                  about: _about.text.trim(),
                )),
          child: Text(strings.profileSave),
        ),
      ],
    );
  }
}

class _LogPage extends StatefulWidget {
  const _LogPage({required this.groups, required this.group});

  final Groups groups;
  final String group;

  @override
  State<_LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<_LogPage> {
  late Future<List<GroupChange>> _changes;

  @override
  void initState() {
    super.initState();
    _changes = widget.groups.log(widget.group);
  }

  void _retry() {
    setState(() => _changes = widget.groups.log(widget.group));
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final material = MaterialLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings.groupLog)),
      body: FutureBuilder<List<GroupChange>>(
        future: _changes,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: TextButton.icon(
                onPressed: _retry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(strings.groupLogError),
              ),
            );
          }
          final changes = snapshot.data ?? const <GroupChange>[];
          if (changes.isEmpty) {
            return Center(child: Text(strings.groupLogEmpty));
          }
          return ListView(
            children: [
              for (final change in changes)
                ListTile(
                  title: Text(groupChangeText(strings, widget.groups, change)),
                  subtitle: Text(
                    '${material.formatShortDate(change.time.toLocal())} '
                    '${material.formatTimeOfDay(TimeOfDay.fromDateTime(change.time.toLocal()))}',
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
