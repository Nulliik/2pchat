import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import '../groups/group_dialogs.dart';
import '../groups/group_models.dart';
import '../groups/group_page.dart';
import '../l10n/app_localizations.dart';
import '../lock/app_lock.dart';
import '../lock/lock_screen.dart';
import '../network/network_page.dart';
import '../messenger/background_mode.dart';
import '../messenger/contact_chat_page.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/pair_page.dart';
import '../messenger/profile_dialog.dart';
import '../messenger/settings_dialog.dart';
import '../peer/peer_message_store.dart';
import '../peer/peer_notifications.dart';
import '../profile/preview_profile.dart';
import '../update/update_page.dart';
import 'chat_sidebar.dart';
import 'chat_store.dart';
import 'chat_thread.dart';
import 'chat_view_model.dart';
import 'conversation_preferences.dart';

class ChatWorkspace extends StatefulWidget {
  const ChatWorkspace({
    super.key,
    required this.store,
    this.profile,
    this.hub,
    this.notifications,
    this.hubFailed = false,
    this.onErase,
    this.lock,
  });

  final ChatStore store;
  final PreviewProfile? profile;

  /// The application engine; null where it does not run yet (Android) or
  /// failed to start ([hubFailed]).
  final MessengerHub? hub;
  final bool hubFailed;

  /// Erases the profile after the user confirmed it.
  final VoidCallback? onErase;
  final AppLock? lock;

  /// Message notification settings; present together with [hub].
  final PeerNotifications? notifications;

  @override
  State<ChatWorkspace> createState() => _ChatWorkspaceState();
}

class _ChatWorkspaceState extends State<ChatWorkspace> {
  late final ChatViewModel _model;
  late final ConversationPreferences _preferences;
  late final AppLifecycleListener _lifecycle;
  String? _activePeer;

  /// Where the conversation of [_activePeer] opens.
  PeerMessage? _openAt;
  String? _activeGroup;
  bool _showConversation = false;
  bool _creating = false;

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
    unawaited(_preferences.load());
    unawaited(_model.loadConversations());
    if (widget.hubFailed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).engineError)),
        );
      });
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _preferences.dispose();
    _model.dispose();
    super.dispose();
  }

  void _openContact(String peer, [PeerMessage? message]) {
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_preferences.flush());
    setState(() {
      _activePeer = peer;
      _openAt = message;
      _activeGroup = null;
      _showConversation = true;
    });
  }

  void _openGroup(String group) {
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_preferences.flush());
    setState(() {
      _activePeer = null;
      _activeGroup = group;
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

  Future<void> _pair() async {
    final hub = widget.hub!;
    final peer = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => PairPage(hub: hub)));
    if (peer != null && mounted) _openContact(peer);
  }

  Future<void> _settings() async {
    final notifications = widget.notifications;
    final erase = widget.onErase;
    if (notifications == null && erase == null) return;
    final background = BackgroundMode.supported
        ? await BackgroundMode.enabled()
        : null;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => SettingsDialog(
        notifications: notifications,
        background: background,
        onErase: erase == null
            ? null
            : () async {
                await _preferences.prepareForErase();
                if (mounted) erase();
              },
        onNetwork: widget.hub == null
            ? null
            : () => NetworkPage.open(context, widget.hub!),
        updates: widget.hub?.updates.supported ?? false
            ? widget.hub!.updates
            : null,
        onLock: widget.lock == null
            ? null
            : () => openLockSettings(context, widget.lock!),
        onProfile: widget.hub == null
            ? null
            : () => showDialog<void>(
                context: context,
                builder: (_) => ProfileDialog(hub: widget.hub!),
              ),
      ),
    );
  }

  void _open(Conversation conversation) {
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_preferences.flush());
    setState(() {
      _activePeer = null;
      _activeGroup = null;
      _showConversation = true;
    });
    if (conversation.id != _model.activeId) {
      unawaited(_model.select(conversation.id));
    }
  }

  void _showList() {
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
              updates: hub?.updates,
              onUpdate: hub == null
                  ? null
                  : () => UpdatePage.open(context, hub.updates),
              onNewGroup: groups?.on ?? false ? _newGroup : null,
              onOpen: _open,
              onFind: hub == null ? null : _pair,
              onOpenPeer: _openContact,
              onMutePeer: hub?.setMuted,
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
            return PopScope(
              canPop: wide || !showThread,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && !wide && showThread) _showList();
              },
              child: Row(
                children: [
                  Offstage(
                    offstage: !showList,
                    child: TickerMode(
                      enabled: showList,
                      child: ExcludeFocus(
                        excluding: !showList,
                        child: SizedBox(
                          width: wide ? 320 : constraints.maxWidth,
                          child: sidebar,
                        ),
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
                              onBack: onBack,
                            )
                          : group != null
                          ? GroupPage(
                              key: ValueKey('group-page-$group'),
                              hub: hub!,
                              group: group,
                              preferences: _preferences,
                              onBack: onBack,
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
                              onBack: onBack,
                            ),
                    ),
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
