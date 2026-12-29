import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import '../groups/group_dialogs.dart';
import '../groups/group_models.dart';
import '../groups/group_page.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../lock/app_lock.dart';
import '../lock/lock_screen.dart';
import '../network/network_page.dart';
import '../network/network_debugger_page.dart';
import '../network/traffic_page.dart';
import '../messenger/app_icon_page.dart';
import '../messenger/background_mode.dart';
import '../messenger/blocked.dart';
import '../messenger/contact_chat_page.dart';
import '../messenger/contact_requests.dart';
import '../messenger/message_selection.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/pair_page.dart';
import '../messenger/profile_dialog.dart';
import '../messenger/settings_page.dart';
import '../messenger/storage_page.dart';
import '../media/speech_packs_page.dart';
import '../media/voice.dart' show recognizesSpeech;
import '../peer/peer_message_store.dart';
import '../peer/peer_routes.dart';
import '../peer/peer_notifications.dart';
import '../profile/backup/backup_file.dart';
import '../profile/backup/backup_page.dart';
import '../profile/backup/move_page.dart';
import '../profile/invite_links.dart';
import '../profile/preview_profile.dart';
import '../theme/twopchat_theme.dart';
import '../update/update_page.dart';
import 'chat_sidebar.dart';
import 'peer_chat_actions.dart';
import 'chat_store.dart';
import 'chat_thread.dart';
import 'haptics.dart';
import 'chat_view_model.dart';
import 'local_files.dart';
import 'conversation_preferences.dart';
import 'sqlite_chat_store.dart';

class ChatWorkspace extends StatefulWidget {
  const ChatWorkspace({
    super.key,
    required this.store,
    this.profile,
    this.hub,
    this.notifications,
    this.hubFailed = false,
    this.onErase,
    this.onMoved,
    this.lock,
    this.accent = TwopchatAccent.mint,
    this.onAccentChanged,
    this.themeMode = ThemeMode.system,
    this.onThemeModeChanged,
    this.amoled = false,
    this.onAmoledChanged,
    this.locale = const Locale('en'),
    this.onLocaleChanged,
    this.reduceMotion = false,
    this.onReduceMotionChanged,
    this.networkHints = true,
    this.onNetworkHintsChanged,
  });

  final ChatStore store;
  final PreviewProfile? profile;

  /// The application engine; null where it does not run yet (Android) or
  /// failed to start ([hubFailed]).
  final MessengerHub? hub;
  final bool hubFailed;

  /// Erases the profile after the user confirmed it.
  final VoidCallback? onErase;

  /// The profile went to another device.
  final VoidCallback? onMoved;
  final AppLock? lock;
  final TwopchatAccent accent;
  final ValueChanged<TwopchatAccent>? onAccentChanged;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;
  final bool amoled;
  final ValueChanged<bool>? onAmoledChanged;
  final Locale locale;
  final ValueChanged<Locale>? onLocaleChanged;
  final bool reduceMotion;
  final ValueChanged<bool>? onReduceMotionChanged;
  final bool networkHints;
  final ValueChanged<bool>? onNetworkHintsChanged;

  /// Message notification settings; present together with [hub].
  final PeerNotifications? notifications;

  @override
  State<ChatWorkspace> createState() => _ChatWorkspaceState();
}

class _ChatWorkspaceState extends State<ChatWorkspace> {
  late final ChatViewModel _model;
  late final LocalFileStore? _files = switch (widget.hub) {
    final hub? => EngineLocalFiles(hub.engine),
    null => null,
  };
  late final ConversationPreferences _preferences;
  late final AppLifecycleListener _lifecycle;
  String? _activePeer;

  /// Where the conversation of [_activePeer] opens.
  PeerMessage? _openAt;
  String? _activeGroup;
  bool _showConversation = false;
  bool _showContacts = false;
  bool _showSettings = false;
  bool _settingsReturnToConversation = false;
  bool? _backgroundEnabled;
  bool _creating = false;
  OpenedInvite? _invite;
  final _back = BackGuard();

  @override
  void initState() {
    super.initState();
    _model = ChatViewModel(widget.store);
    _preferences = ConversationPreferences(
      widget.profile ?? widget.hub?.profile,
      owner: widget.hub?.fingerprint,
      onSaveError: () {
        if (mounted) {
          showChatError(context, AppLocalizations.of(context).saveError);
        }
      },
    );
    _lifecycle = AppLifecycleListener(
      onInactive: () => unawaited(_preferences.flush()),
      onExitRequested: () async {
        await _preferences.flush();
        return AppExitResponse.exit;
      },
    );
    widget.hub?.addListener(_checkKeys);
    _checkKeys();
    unawaited(_preferences.load());
    if (widget.hub != null && InviteLinks.supported) {
      InviteLinks.instance
        ..addListener(_takeInvite)
        ..listen();
      unawaited(_takeInvite());
    }
    unawaited(
      _model.loadConversations().then((_) async {
        // Clear copies of an earlier version, sealed now that the engine runs.
        if (_files case final files? when mounted) {
          await _model.sealLegacyAttachments(files);
        }
      }),
    );
    if (widget.hubFailed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).engineError)),
        );
      });
    }
  }

  final _warned = <String>{};
  bool _warningOpen = false;

  void _checkKeys() {
    final hub = widget.hub;
    if (hub == null || _warningOpen) return;
    final peer = hub.keyWarnings
        .where((id) => !_warned.contains(id))
        .firstOrNull;
    if (peer == null) return;
    _warningOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final thread = hub.thread(peer);
      if (thread != null && thread.saved) {
        _warned.add(peer);
        await showContactKeyWarning(context, thread.title);
      }
      _warningOpen = false;
      if (mounted) _checkKeys();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    widget.hub?.removeListener(_checkKeys);
    InviteLinks.instance.removeListener(_takeInvite);
    _lifecycle.dispose();
    _preferences.dispose();
    _model.dispose();
    super.dispose();
  }

  void _openContact(String peer, [PeerMessage? message]) {
    Haptics.select();
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_preferences.flush());
    setState(() {
      _activePeer = peer;
      _openAt = message;
      _activeGroup = null;
      _showContacts = false;
      _showSettings = false;
      _showConversation = true;
    });
  }

  Future<void> _clearPeerHistory(String peer) async {
    final hub = widget.hub;
    if (hub == null) return;
    await confirmAndClearPeerHistory(
      context,
      peer: peer,
      clearHistory: hub.clearHistoryResult,
    );
  }

  Future<void> _deletePeerChat(String peer) async {
    final hub = widget.hub;
    if (hub == null) return;
    await confirmAndDeletePeerChat(
      context,
      peer: peer,
      deleteChat: hub.deleteChat,
      removeNotificationOverride: (peer) async {
        await widget.notifications?.forgetConversation(
          PeerNotifications.peerConversation(peer),
        );
      },
      removeSavedState: (peer) => _preferences.removeConversation(
        ConversationPreferences.peerKey(peer),
      ),
      onDeleted: (peer) {
        if (!mounted || _activePeer != peer) return;
        setState(() {
          _activePeer = null;
          _openAt = null;
          _showConversation = false;
        });
      },
    );
  }

  void _openGroup(String group) {
    Haptics.select();
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_preferences.flush());
    setState(() {
      _activePeer = null;
      _activeGroup = group;
      _showContacts = false;
      _showSettings = false;
      _showConversation = true;
    });
  }

  Future<void> _newGroup() async {
    final group = await showNewGroup(context, widget.hub!);
    if (group != null && mounted) _openGroup(group);
  }

  Future<void> _groupInvite(GroupInvite invite) async {
    final group = await showGroupInvite(context, widget.hub!, invite);
    if (group != null && mounted) _openGroup(group);
  }

  Future<void> _declineGroupInvite(GroupInvite invite) async {
    final hub = widget.hub;
    if (hub == null) return;
    final name = hub.ownProfile.name.trim();
    if (name.isEmpty) {
      final group = await showGroupInvite(context, hub, invite);
      if (group != null && mounted) _openGroup(group);
      return;
    }
    await hub.groups.decline(invite, name: name);
  }

  void _pair() {
    Haptics.select();
    setState(() {
      _showContacts = true;
      _showSettings = false;
      _showConversation = false;
    });
  }

  /// Shows the invitation link the application was opened with. The user
  /// starts the search: any web page can open a link.
  Future<void> _takeInvite() async {
    final link = await InviteLinks.instance.take();
    if (link == null || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _invite = OpenedInvite(link);
    _pair();
  }

  Future<void> _settings() async {
    Haptics.select();
    final returnToConversation = _showConversation;
    final background = BackgroundMode.supported
        ? await BackgroundMode.enabled()
        : null;
    if (!mounted) return;
    setState(() {
      _backgroundEnabled = background;
      _settingsReturnToConversation = returnToConversation;
      _showSettings = true;
      _showContacts = false;
      _showConversation = false;
    });
  }

  void _open(Conversation conversation) {
    Haptics.select();
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_preferences.flush());
    setState(() {
      _activePeer = null;
      _activeGroup = null;
      _showContacts = false;
      _showSettings = false;
      _showConversation = true;
    });
    if (conversation.id != _model.activeId) {
      unawaited(_model.select(conversation.id));
    }
  }

  void _showList() {
    Haptics.select();
    unawaited(_preferences.flush());
    setState(() => _showConversation = false);
  }

  Future<void> _create() async {
    setState(() => _creating = true);
    try {
      final title = await showDialog<String>(
        context: context,
        builder: (_) => const _NewConversationDialog(),
      );
      if (!mounted || title == null) return;
      final conversation = await _model.createConversation(title);
      if (mounted) _open(conversation);
    } on Exception {
      if (mounted) {
        showChatError(context, AppLocalizations.of(context).createError);
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  WriteBackup _writeBackup(MessengerHub hub, SqliteChatStore store) =>
      (target, password, onMessages) async {
        await _preferences.flush();
        return createBackup(
          hub,
          store,
          target,
          password,
          onMessages: onMessages,
        );
      };

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([
          _model,
          _preferences,
          ?widget.hub,
          ?widget.hub?.groups,
        ]),
        builder: (context, _) => LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 760;
            final hub = widget.hub;
            final peer = hub == null ? null : _activePeer;
            final group = hub == null ? null : _activeGroup;
            final groups = hub?.groups;
            final active = _model.conversations
                .where((item) => item.id == _model.activeId)
                .firstOrNull;
            final showThread =
                (peer != null || group != null || active != null) &&
                !_showContacts &&
                !_showSettings &&
                (wide || _showConversation);
            final showList = wide || !showThread;
            final onBack = wide ? null : _showList;
            final sidebar = ConversationList(
              model: _model,
              preferences: _preferences,
              wide: wide,
              activePeer: peer,
              groups: groups,
              activeGroup: group,
              onOpenGroup: _openGroup,
              onInvite: _groupInvite,
              onDeclineInvite: _declineGroupInvite,
              requests: hub?.requests.keys.toList() ?? const [],
              requestNames: {
                for (final peer in hub?.requests.keys ?? const <String>[])
                  peer: hub!.statedProfile(peer).name,
              },
              onRequest: hub == null
                  ? null
                  : (peer) => answerContactRequest(context, hub, peer),
              updates: hub?.updates,
              onUpdate: hub == null
                  ? null
                  : () => UpdatePage.open(context, hub.updates),
              profileName: hub?.ownProfile.name ?? '',
              profileAvatar: hub?.ownProfile.avatar,
              onNewGroup: groups?.on ?? false ? _newGroup : null,
              onOpen: _open,
              onFind: hub == null
                  ? null
                  : () {
                      _invite = null;
                      _pair();
                    },
              onOpenPeer: _openContact,
              onMutePeer: hub?.setMuted,
              onClearHistory: hub == null ? null : _clearPeerHistory,
              onDeleteChat: hub == null ? null : _deletePeerChat,
              network: hub?.threads ?? const [],
              onSettings: hub == null && widget.onErase == null
                  ? null
                  : _settings,
              onCreate:
                  _creating ||
                      _model.loadingConversations ||
                      _model.conversationsFailed
                  ? null
                  : _create,
            );
            final showSettings = !showThread && _showSettings;
            final showContacts = !showThread && !showSettings && _showContacts;
            // Keep the chat list readable without crowding the composer in split view.
            final listWidth = wide
                ? (constraints.maxWidth * .28).clamp(280.0, 420.0)
                : constraints.maxWidth;
            final settings = SettingsPage(
              notifications: widget.notifications,
              background: _backgroundEnabled,
              onBack: () => setState(() {
                _showSettings = false;
                _showConversation = _settingsReturnToConversation;
              }),
              profileName: hub?.ownProfile.name ?? '',
              profileAvatar: hub?.ownProfile.avatar,
              accent: widget.accent,
              onAccentChanged: widget.onAccentChanged,
              themeMode: widget.themeMode,
              onThemeModeChanged: widget.onThemeModeChanged,
              amoled: widget.amoled,
              onAmoledChanged: widget.onAmoledChanged,
              locale: widget.locale,
              onLocaleChanged: widget.onLocaleChanged,
              reduceMotion: widget.reduceMotion,
              onReduceMotionChanged: widget.onReduceMotionChanged,
              networkHints: widget.networkHints,
              onNetworkHintsChanged: widget.onNetworkHintsChanged,
              appIcons: AppIcons.supported ? const AppIcons() : null,
              onErase: widget.onErase == null
                  ? null
                  : () async {
                      await _preferences.prepareForErase();
                      if (mounted) widget.onErase!();
                    },
              onNetwork: hub == null
                  ? null
                  : () => NetworkPage.open(context, hub),
              onYggdrasil: hub == null
                  ? null
                  : () => YggdrasilSettingsPage.open(
                      context,
                      hub,
                      networkHints: widget.networkHints,
                    ),
              onTor: hub == null
                  ? null
                  : () => TorSettingsPage.open(
                      context,
                      hub,
                      networkHints: widget.networkHints,
                    ),
              onTrackers: hub == null
                  ? null
                  : () => TrackersPage.open(context, hub.network),
              onTraffic: hub == null
                  ? null
                  : () => TrafficPage.open(context, hub.traffic),
              onSpeechPacks: hub == null || !recognizesSpeech
                  ? null
                  : () => SpeechPacksPage.open(context, hub.voice),
              onStorage: hub == null
                  ? null
                  : () => StoragePage.open(context, hub),
              onBackup: switch (widget.store) {
                final SqliteChatStore store when hub != null => () => unawaited(
                  BackupPage.open(context, _writeBackup(hub, store)),
                ),
                _ => null,
              },
              onMove: switch (widget.store) {
                final SqliteChatStore store
                    when hub != null && widget.onMoved != null =>
                  () => unawaited(
                    MovePage.show(
                      context,
                      source: MoveSource(
                        write: _writeBackup(hub, store),
                        setOffline: hub.setOffline,
                        switchOff: () => setMoved(hub.profile, true),
                        onMoved: widget.onMoved!,
                      ),
                    ),
                  ),
                _ => null,
              },
              onNetworkReset: hub == null
                  ? null
                  : () => NetworkResetPage.open(context, hub),
              onNetworkDebugger: hub == null
                  ? null
                  : () => NetworkDebuggerPage.open(context, hub),
              portMapping: hub?.network.portMapping,
              onPortMappingChanged:
                  hub != null && hub.network.mode.allows(PeerRoute.direct)
                  ? (on) => unawaited(hub.setPortMapping(on))
                  : null,
              updates: hub?.updates.supported ?? false ? hub!.updates : null,
              onLock: widget.lock == null
                  ? null
                  : () => openLockSettings(context, widget.lock!),
              onBlocked: hub == null
                  ? null
                  : () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(builder: (_) => BlockedPage(hub: hub)),
                    ),
              linkPreviews: hub?.linkPreviews,
              onLinkPreviewsChanged: hub == null
                  ? null
                  : (on) => unawaited(
                      hub.setLinkPreviews(on).catchError((Object _) {}),
                    ),
              onProfile: hub == null
                  ? null
                  : () => showDialog<void>(
                      context: context,
                      builder: (_) => ProfileDialog(hub: hub),
                    ),
            );
            final contacts = hub == null
                ? const SizedBox.shrink()
                : PairPage(
                    key: const ValueKey('contacts-page'),
                    hub: hub,
                    onBack: () => setState(() {
                      _showContacts = false;
                      _invite = null;
                    }),
                    onContactAdded: _openContact,
                    embedded: true,
                    invite: _invite,
                  );
            final mainContent = showSettings
                ? settings
                : showContacts
                ? wide
                      ? Row(
                          children: [
                            SizedBox(width: listWidth, child: sidebar),
                            const VerticalDivider(width: 1),
                            Expanded(child: contacts),
                          ],
                        )
                      : contacts
                : Row(
                    children: [
                      // Hidden, not dropped, behind an open chat: a search
                      // in the list is still there on the way back.
                      Offstage(
                        offstage: !showList,
                        child: TickerMode(
                          enabled: showList,
                          child: ExcludeFocus(
                            excluding: !showList,
                            child: SizedBox(width: listWidth, child: sidebar),
                          ),
                        ),
                      ),
                      if (wide && showThread) const VerticalDivider(width: 1),
                      if (showThread)
                        Expanded(
                          key: const ValueKey('conversation-pane'),
                          child: peer != null
                              ? ContactChatPage(
                                  key: ValueKey(peer),
                                  hub: hub!,
                                  peer: peer,
                                  openAt: _openAt,
                                  preferences: _preferences,
                                  notifications: widget.notifications,
                                  onBack: onBack,
                                  back: _back,
                                )
                              : group != null
                              ? GroupPage(
                                  key: ValueKey('group-page-$group'),
                                  hub: hub!,
                                  group: group,
                                  preferences: _preferences,
                                  notifications: widget.notifications,
                                  onBack: onBack,
                                  back: _back,
                                  onOpenPeer: _openContact,
                                  onOpenGroup: _openGroup,
                                  onGone: () {
                                    if (_activeGroup == group) {
                                      setState(() {
                                        _activeGroup = null;
                                        _showConversation = false;
                                      });
                                    }
                                  },
                                )
                              : ChatThread(
                                  key: ValueKey(active!.id),
                                  conversation: active,
                                  model: _model,
                                  preferences: _preferences,
                                  files: _files,
                                  onBack: onBack,
                                ),
                        ),
                    ],
                  );
            return PopScope(
              canPop: wide || (!showThread && !showSettings && !showContacts),
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && !wide && !_back.take()) {
                  if (_showSettings) {
                    setState(() {
                      _showSettings = false;
                      _showConversation = _settingsReturnToConversation;
                    });
                  } else if (_showContacts) {
                    setState(() => _showContacts = false);
                  } else if (showThread) {
                    _showList();
                  }
                }
              },
              child: wide
                  ? Row(
                      children: [
                        NavigationRail(
                          scrollable: true,
                          selectedIndex: showSettings
                              ? 2
                              : (showContacts ? 1 : 0),
                          onDestinationSelected: (index) {
                            if (index == 1) {
                              _pair();
                            } else {
                              setState(() {
                                _showContacts = false;
                                _showSettings = index == 2;
                                _showConversation = false;
                              });
                            }
                          },
                          labelType: NavigationRailLabelType.all,
                          destinations: [
                            NavigationRailDestination(
                              icon: const Icon(
                                Icons.chat_bubble_outline_rounded,
                              ),
                              selectedIcon: const Icon(Icons.chat_rounded),
                              label: Text(AppLocalizations.of(context).chats),
                            ),
                            NavigationRailDestination(
                              icon: const Icon(Icons.people_outline_rounded),
                              selectedIcon: const Icon(Icons.people_rounded),
                              label: Text(
                                AppLocalizations.of(context).findFriend,
                              ),
                            ),
                            NavigationRailDestination(
                              icon: const Icon(Icons.settings_outlined),
                              selectedIcon: const Icon(Icons.settings_rounded),
                              label: Text(
                                AppLocalizations.of(context).settings,
                              ),
                            ),
                          ],
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(
                          child: AnimatedSwitcher(
                            duration:
                                widget.reduceMotion ||
                                    MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 240),
                            reverseDuration:
                                widget.reduceMotion ||
                                    MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0.035, 0),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                            child: KeyedSubtree(
                              key: ValueKey((showContacts, showSettings)),
                              child: mainContent,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      children: [
                        Expanded(
                          child: AnimatedSwitcher(
                            duration:
                                widget.reduceMotion ||
                                    MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 240),
                            reverseDuration:
                                widget.reduceMotion ||
                                    MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0, 0.035),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                            child: KeyedSubtree(
                              key: ValueKey((showContacts, showSettings)),
                              child: mainContent,
                            ),
                          ),
                        ),
                        if (!showThread &&
                            MediaQuery.viewInsetsOf(context).bottom == 0) ...[
                          const Divider(),
                          NavigationBar(
                            selectedIndex: showSettings
                                ? 2
                                : (showContacts ? 1 : 0),
                            onDestinationSelected: (index) {
                              if (index == 0) {
                                Haptics.select();
                                setState(() {
                                  _showContacts = false;
                                  _showSettings = false;
                                });
                              } else if (index == 1 && !showContacts) {
                                _pair();
                              } else if (index == 2 && !showSettings) {
                                unawaited(_settings());
                              }
                            },
                            destinations: [
                              NavigationDestination(
                                icon: const Icon(
                                  Icons.chat_bubble_outline_rounded,
                                ),
                                selectedIcon: const Icon(Icons.chat_rounded),
                                label: AppLocalizations.of(context).chats,
                              ),
                              NavigationDestination(
                                icon: const Icon(Icons.people_outline_rounded),
                                label:
                                    constraints.maxWidth < 360 ||
                                        MediaQuery.textScalerOf(context)
                                                .scale(16) >
                                            19
                                    ? AppLocalizations.of(context)
                                          .searchAddressFind
                                    : AppLocalizations.of(context).findFriend,
                              ),
                              NavigationDestination(
                                icon: const Icon(Icons.settings_outlined),
                                label: AppLocalizations.of(context).settings,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
            );
          },
        ),
      ),
    ),
  );
}

class _NewConversationDialog extends StatefulWidget {
  const _NewConversationDialog();

  @override
  State<_NewConversationDialog> createState() => _NewConversationDialogState();
}

class _NewConversationDialogState extends State<_NewConversationDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _name.text.trim();
    if (title.isNotEmpty) Navigator.of(context).pop(title);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.newChat),
      content: TextField(
        enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
            .enabled,
        key: const ValueKey('chat-name'),
        controller: _name,
        autofocus: true,
        maxLength: 60,
        decoration: InputDecoration(
          labelText: strings.chatName,
          counterText: '',
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('create-chat'),
          onPressed: _name.text.trim().isEmpty ? null : _submit,
          child: Text(strings.create),
        ),
      ],
    );
  }
}

Future<void> showContactKeyWarning(BuildContext context, String title) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          scrollable: true,
          title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
          content: Text(AppLocalizations.of(context).contactKeyMismatch),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).okButtonLabel),
            ),
          ],
        ),
      ),
    );
