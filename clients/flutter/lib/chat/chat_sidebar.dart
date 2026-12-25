import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../groups/group_models.dart';
import '../groups/group_invite_avatar.dart';
import '../groups/group_page.dart';
import '../groups/group_text.dart';
import '../groups/groups.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../messenger/message_actions.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/presence_text.dart';
import '../messenger/profile_dialog.dart';
import '../update/update_service.dart';
import 'chat_store.dart';
import 'chat_thread.dart';
import 'chat_view_model.dart';
import 'conversation_actions.dart';
import 'conversation_preferences.dart';
import 'conversation_row.dart';

class ConversationList extends StatefulWidget {
  const ConversationList({
    super.key,
    required this.model,
    required this.preferences,
    required this.wide,
    required this.onOpen,
    required this.onCreate,
    required this.onFind,
    required this.onOpenPeer,
    this.onMutePeer,
    this.onClearHistory,
    this.onDeleteChat,
    required this.network,
    this.activePeer,
    this.groups,
    this.activeGroup,
    this.onOpenGroup,
    this.onInvite,
    this.onDeclineInvite,
    this.requests = const [],
    this.requestNames = const {},
    this.onRequest,
    this.onNewGroup,
    this.onSettings,
    this.updates,
    this.onUpdate,
    this.profileName = '',
    this.profileAvatar,
  });

  final ChatViewModel model;
  final ConversationPreferences preferences;
  final bool wide;
  final ValueChanged<Conversation> onOpen;
  final VoidCallback? onCreate;
  final VoidCallback? onFind;
  final ValueChanged<String> onOpenPeer;
  final Future<void> Function(String, bool)? onMutePeer;
  final Future<void> Function(String)? onClearHistory;
  final Future<void> Function(String)? onDeleteChat;
  final List<HubThread> network;
  final String? activePeer;
  final Groups? groups;
  final String? activeGroup;
  final ValueChanged<String>? onOpenGroup;
  final ValueChanged<GroupInvite>? onInvite;
  final Future<void> Function(GroupInvite)? onDeclineInvite;

  /// Fingerprints of strangers who found the search address.
  final List<String> requests;

  /// The names requests gave of themselves, where they gave one.
  final Map<String, String> requestNames;
  final ValueChanged<String>? onRequest;
  final VoidCallback? onNewGroup;
  final VoidCallback? onSettings;
  final UpdateService? updates;
  final VoidCallback? onUpdate;
  final String profileName;
  final Uint8List? profileAvatar;

  @override
  State<ConversationList> createState() => _ConversationListState();
}

class _ConversationListState extends State<ConversationList> {
  bool _searching = false;
  bool _showGroups = false;
  bool _unreadOnly = false;
  double _tabSwipeDistance = 0;
  String _query = '';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _search.clear();
    setState(() => _query = '');
  }

  void _toggleSearch() {
    _search.clear();
    setState(() {
      _searching = !_searching;
      _query = '';
    });
  }

  bool _matches(String title, String? preview) =>
      title.toLowerCase().contains(_query) ||
      (preview?.replaceAll('\n', ' ').toLowerCase().contains(_query) ?? false);

  void _onTabSwipeEnd(DragEndDetails details) {
    final distance = _tabSwipeDistance;
    _tabSwipeDistance = 0;
    final velocity = details.primaryVelocity ?? 0;
    final direction = distance.abs() >= 48
        ? distance
        : velocity.abs() >= 300
        ? velocity
        : 0;
    if (direction == 0) return;

    final rtl = Directionality.of(context) == TextDirection.rtl;
    final showGroups = rtl ? direction > 0 : direction < 0;
    if (showGroups != _showGroups) setState(() => _showGroups = showGroups);
  }

  Widget _tabContentTransition(Widget child, Animation<double> animation) {
    if (MediaQuery.of(context).reduceMotion) {
      return FadeTransition(opacity: animation, child: child);
    }

    final enteringGroups = _showGroups;
    final isGroups = child.key == const ValueKey('group-tab-content');
    final isEntering = isGroups == enteringGroups;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final groupOffset = rtl ? -0.14 : 0.14;
    final enteringOffset = Offset(
      enteringGroups ? groupOffset : -groupOffset,
      0,
    );
    final begin = isEntering ? enteringOffset : -enteringOffset;
    final position = Tween<Offset>(
      begin: begin,
      end: Offset.zero,
    ).animate(animation);

    return SlideTransition(
      key: const ValueKey('conversation-tab-slide-transition'),
      position: position,
      child: FadeTransition(opacity: animation, child: child),
    );
  }

  bool _isPinned(HubThread thread) =>
      widget.preferences.isPinned(ConversationPreferences.peerKey(thread.peer));

  Future<void> _actions(
    BuildContext row,
    Offset? position,
    HubThread thread,
  ) async {
    final key = ConversationPreferences.peerKey(thread.peer);
    final action = await showConversationActions(
      row,
      pinned: widget.preferences.isPinned(key),
      muted: thread.muted,
      peerConversation:
          widget.onClearHistory != null && widget.onDeleteChat != null,
      position: position,
    );
    if (!mounted) return;
    try {
      switch (action) {
        case ConversationAction.pin:
          await widget.preferences.setPinned(
            key,
            !widget.preferences.isPinned(key),
          );
        case ConversationAction.mute:
          await widget.onMutePeer?.call(thread.peer, !thread.muted);
        case ConversationAction.clearHistory:
          await widget.onClearHistory?.call(thread.peer);
        case ConversationAction.deleteChat:
          await widget.onDeleteChat?.call(thread.peer);
        case null:
          break;
      }
    } catch (_) {
      if (mounted) {
        showChatError(context, AppLocalizations.of(context).contactsError);
      }
    }
  }

  Widget _peerRow(BuildContext context, HubThread thread) {
    final strings = AppLocalizations.of(context);
    final last = thread.last;
    final draft = widget.preferences.hasDraft(
      ConversationPreferences.peerKey(thread.peer),
    );
    final typing = thread.typing && thread.presence == PeerPresence.online;
    final showTyping = !draft && typing && _query.isEmpty;
    return ConversationRow(
      key: ValueKey('peer-${thread.peer}'),
      selected: widget.wide && thread.peer == widget.activePeer,
      pinned: _isPinned(thread),
      avatar: PresenceDot(
        presence: thread.shownPresence,
        child: ProfileAvatar(name: thread.title, avatar: thread.profile.avatar),
      ),
      title: thread.title,
      preview: draft && _query.isEmpty
          ? strings.chatDraft
          : last == null || showTyping
          ? presenceText(
              context,
              presence: thread.shownPresence,
              typing: thread.typing,
              lastSeen: thread.lastSeen,
            )
          : messagePreview(strings, last),
      typing: showTyping || draft && _query.isEmpty,
      activity: thread.lastActivity ?? last?.time,
      unread: thread.unread,
      muted: thread.muted,
      onTap: () => widget.onOpenPeer(thread.peer),
      onActions: (context, at) => _actions(context, at, thread),
    );
  }

  bool _isGroupPinned(GroupRow row) =>
      widget.preferences.isPinned(ConversationPreferences.groupKey(row.id));

  Future<void> _groupActions(
    BuildContext context,
    Offset? position,
    GroupRow row,
  ) async {
    final key = ConversationPreferences.groupKey(row.id);
    final action = await showConversationActions(
      context,
      pinned: widget.preferences.isPinned(key),
      muted: row.muted,
      position: position,
    );
    if (!mounted) return;
    try {
      switch (action) {
        case ConversationAction.pin:
          await widget.preferences.setPinned(
            key,
            !widget.preferences.isPinned(key),
          );
        case ConversationAction.mute:
          await widget.groups!.run(row.id, 'mute', {'on': !row.muted});
        case ConversationAction.clearHistory || ConversationAction.deleteChat:
          break;
        case null:
          break;
      }
    } catch (_) {
      if (mounted) {
        showChatError(
          this.context,
          AppLocalizations.of(this.context).groupActionError,
        );
      }
    }
  }

  Widget _groupRow(BuildContext context, GroupRow row) {
    final strings = AppLocalizations.of(context);
    final groups = widget.groups!;
    final draft =
        _query.isEmpty &&
        widget.preferences.hasDraft(ConversationPreferences.groupKey(row.id));
    final typing = groups.typing(row.id);
    final last = row.last;
    final colors = Theme.of(context).colorScheme;
    return ConversationRow(
      key: ValueKey('group-${row.id}'),
      selected: widget.wide && row.id == widget.activeGroup,
      pinned: _isGroupPinned(row),
      avatar: Stack(
        children: [
          GroupAvatar(groups: groups, row: row),
          PositionedDirectional(
            end: 0,
            bottom: 0,
            child: Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors.surfaceContainerLow,
              ),
              child: Icon(Icons.group_rounded, size: 11, color: colors.primary),
            ),
          ),
        ],
      ),
      title: row.title,
      preview: draft
          ? strings.chatDraft
          : typing.isNotEmpty
          ? strings.groupTyping(typing.take(3).join(', '))
          : switch (row.state) {
              GroupState.joining => strings.groupJoining,
              GroupState.left => strings.groupIsLeft,
              GroupState.banned => strings.groupIsBanned,
              GroupState.frozen => strings.groupIsFrozen,
              GroupState.broken => strings.groupIsBroken,
              GroupState.active =>
                last == null
                    ? strings.groupMembers(row.members)
                    : groupLastText(strings, groups, last),
            },
      typing: draft || typing.isNotEmpty,
      activity: row.time,
      unread: row.unread,
      muted: row.muted,
      mention: row.mention,
      onTap: () => widget.onOpenGroup!(row.id),
      onActions: (context, at) => _groupActions(context, at, row),
    );
  }

  Widget _requestRow(BuildContext context, String peer) {
    final strings = AppLocalizations.of(context);
    return ListTile(
      key: ValueKey('request-$peer'),
      leading: const CircleAvatar(child: Icon(Icons.person_add_alt_1_rounded)),
      title: Text(strings.contactRequestsTitle),
      subtitle: Text(
        switch (widget.requestNames[peer]) {
          final name? when name.isNotEmpty =>
            '$name (${strings.contactRequestStated.toLowerCase()})',
          _ => '${strings.contactRequestFrom}: ${peer.substring(0, 12)}…',
        },
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => widget.onRequest!(peer),
    );
  }

  Widget _inviteRow(BuildContext context, GroupInvite invite) {
    return _GroupInviteCard(
      key: ValueKey('invite-${invite.id}'),
      invite: invite,
      inviter: widget.groups!.nameOf(invite.from, ''),
      onAccept: widget.onInvite == null
          ? null
          : () async => widget.onInvite!(invite),
      onDecline: widget.onDeclineInvite == null
          ? null
          : () => widget.onDeclineInvite!(invite),
    );
  }

  Widget _emptyChats(
    BuildContext context,
    AppLocalizations strings,
    ThemeData theme,
    ColorScheme colors,
  ) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.forum_outlined, size: 36, color: colors.onSurfaceVariant),
          const SizedBox(height: 16),
          Text(
            strings.chatsEmptyTitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            strings.chatsEmptyHint,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          if (widget.onFind case final find?) ...[
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: find,
              icon: const Icon(Icons.person_search_outlined),
              label: Text(strings.findFriend),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _localRow(BuildContext context, Conversation chat) {
    final strings = AppLocalizations.of(context);
    final draft =
        _query.isEmpty &&
        widget.preferences.hasDraft(ConversationPreferences.localKey(chat.id));
    return ConversationRow(
      key: ValueKey('chat-${chat.id}'),
      title: chat.title ?? strings.savedMessages,
      preview: draft
          ? strings.chatDraft
          : chat.lastMessage?.body ?? strings.noMessages,
      activity: chat.lastMessage?.time,
      avatar: ChatAvatar(conversation: chat),
      selected:
          widget.wide &&
          widget.activePeer == null &&
          widget.activeGroup == null &&
          chat.id == widget.model.activeId,
      typing: draft,
      onTap: () => widget.onOpen(chat),
    );
  }

  Widget _unreadFilterButton(AppLocalizations strings) => IconButton(
    key: const ValueKey('conversation-unread-filter'),
    tooltip: _unreadOnly ? strings.chatsShowAll : strings.chatsUnreadOnly,
    isSelected: _unreadOnly,
    onPressed: () => setState(() => _unreadOnly = !_unreadOnly),
    icon: const Icon(Icons.filter_alt_outlined),
    selectedIcon: const Icon(Icons.filter_alt_rounded),
  );

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final material = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final model = widget.model;
    final matched = widget.network.where((thread) {
      if (_unreadOnly && thread.unread == 0) return false;
      if (_query.isEmpty) return true;
      final last = thread.last;
      return _matches(
        thread.title,
        last == null ? null : messagePreview(strings, last),
      );
    }).toList();
    final groups = widget.groups;
    final matchedGroups = [
      if (groups != null)
        for (final row in groups.rows)
          if ((!_unreadOnly || row.unread > 0) &&
              (_query.isEmpty ||
                  _matches(
                    row.title,
                    row.last == null
                        ? null
                        : groupLastText(strings, groups, row.last!),
                  )))
            row,
    ];
    final invites = !_unreadOnly && _query.isEmpty
        ? groups?.invites ?? const <GroupInvite>[]
        : const <GroupInvite>[];
    final rows = [
      for (final thread in matched)
        (
          group: false,
          pinned: _isPinned(thread),
          time: thread.lastActivity ?? thread.last?.time,
          build: () => _peerRow(context, thread),
        ),
      for (final row in matchedGroups)
        (
          group: true,
          pinned: _isGroupPinned(row),
          time: row.time,
          build: () => _groupRow(context, row),
        ),
    ];
    // Without groups, contacts keep the order supplied by the hub. Once both
    // kinds are present, preserve their existing activity-based ordering.
    if (matchedGroups.isNotEmpty) {
      final early = DateTime.fromMillisecondsSinceEpoch(0);
      mergeSort(
        rows,
        compare: (a, b) => (b.time ?? early).compareTo(a.time ?? early),
      );
    }
    final peerRows = rows.where((row) => !row.group).toList();
    final groupRows = rows.where((row) => row.group).toList();
    final peers = [
      ...peerRows.where((row) => row.pinned),
      ...peerRows.where((row) => !row.pinned),
    ];
    final groupChats = [
      ...groupRows.where((row) => row.pinned),
      ...groupRows.where((row) => !row.pinned),
    ];
    final tabs = !widget.wide && groups != null;
    final showPersonal = !tabs || !_showGroups;
    final showGroups = !tabs || _showGroups;
    final local = _unreadOnly
        ? const <Conversation>[]
        : _query.isEmpty
        ? model.conversations
        : model.conversations.where((chat) {
            return _matches(
              chat.title ?? strings.savedMessages,
              chat.lastMessage?.body,
            );
          }).toList();
    final saved = local.where((chat) => chat.title == null).firstOrNull;
    final localChats = local.where((chat) => chat.title != null).toList();
    final hasPersonalChats =
        saved != null || peers.isNotEmpty || localChats.isNotEmpty;
    final requests = !_unreadOnly && _query.isEmpty && widget.onRequest != null
        ? widget.requests
        : const <String>[];
    final pending = invites.length + requests.length;
    final listItems = <Widget Function()>[];
    if (showGroups) {
      listItems.addAll([
        for (final invite in invites) () => _inviteRow(context, invite),
      ]);
    }
    if (showPersonal) {
      listItems.addAll([
        for (final request in requests) () => _requestRow(context, request),
      ]);
    }
    if (showPersonal && hasPersonalChats) {
      if (!tabs) {
        listItems.add(
          () => _sectionLabel(
            context,
            strings.chatsPersonal,
            const ValueKey('personal-chat-section'),
          ),
        );
      }
      listItems.addAll([
        if (saved != null) () => _localRow(context, saved),
        for (final row in peers) row.build,
        for (final chat in localChats) () => _localRow(context, chat),
      ]);
    }
    if (showGroups && groupChats.isNotEmpty) {
      if (!tabs) {
        listItems.add(
          () => _sectionLabel(
            context,
            strings.chatsGroups,
            const ValueKey('group-chat-section'),
          ),
        );
      }
      listItems.addAll([for (final row in groupChats) row.build]);
    }
    final visibleGroupsEmpty =
        tabs && _showGroups && groupChats.isEmpty && invites.isEmpty;
    final visiblePersonalEmpty =
        tabs && !_showGroups && !hasPersonalChats && requests.isEmpty;
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_searching)
              TextField(
                enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                    .enabled,
                key: const ValueKey('conversation-search'),
                controller: _search,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: material.searchFieldLabel,
                  prefixIcon: IconButton(
                    tooltip: material.closeButtonLabel,
                    onPressed: _toggleSearch,
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _unreadFilterButton(strings),
                      if (_search.text.isNotEmpty)
                        IconButton(
                          tooltip: material.clearButtonTooltip,
                          onPressed: _clearSearch,
                          icon: const Icon(Icons.close_rounded),
                        ),
                    ],
                  ),
                ),
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              )
            else
              Row(
                children: [
                  if (widget.onSettings != null)
                    IconButton(
                      onPressed: widget.onSettings,
                      tooltip: strings.settings,
                      padding: const EdgeInsets.all(4),
                      icon:
                          widget.profileName.trim().isEmpty &&
                              widget.profileAvatar == null
                          ? const Icon(Icons.account_circle_outlined)
                          : ProfileAvatar(
                              name: widget.profileName,
                              avatar: widget.profileAvatar,
                            ),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      strings.chats,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                  _unreadFilterButton(strings),
                  IconButton(
                    tooltip: material.searchFieldLabel,
                    onPressed: _toggleSearch,
                    icon: const Icon(Icons.search_rounded),
                  ),
                  if (widget.onNewGroup case final create?)
                    IconButton.filledTonal(
                      key: const ValueKey('new-group'),
                      tooltip: strings.groupNew,
                      onPressed: create,
                      icon: const Icon(Icons.group_add_outlined),
                    ),
                ],
              ),
            const SizedBox(height: 8),
            if (tabs && !_searching) ...[
              SegmentedButton<bool>(
                key: const ValueKey('conversation-kind-tabs'),
                segments: [
                  ButtonSegment(
                    value: false,
                    label: Text(
                      strings.chatsPersonalTab,
                      key: const ValueKey('personal-kind-tab-label'),
                    ),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text(
                      strings.groups,
                      key: const ValueKey('groups-kind-tab-label'),
                    ),
                  ),
                ],
                selected: {_showGroups},
                onSelectionChanged: (selected) => setState(() {
                  _showGroups = selected.single;
                }),
                expandedInsets: EdgeInsets.zero,
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  selectedForegroundColor: colors.onPrimary,
                  selectedBackgroundColor: colors.primary,
                  foregroundColor: colors.onSurface,
                  backgroundColor: colors.surface,
                  side: BorderSide(color: colors.outline),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                  minimumSize: const Size.fromHeight(50),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (widget.updates case final updates?)
              ListenableBuilder(
                listenable: updates,
                builder: (context, _) => updates.found == null
                    ? const SizedBox.shrink()
                    : ListTile(
                        key: const ValueKey('update-found'),
                        leading: const Icon(Icons.system_update_alt_rounded),
                        title: Text(
                          strings.updateFound(updates.found!.version),
                        ),
                        onTap: widget.onUpdate,
                      ),
              ),
            if (widget.onFind == null &&
                peers.isEmpty &&
                matchedGroups.isEmpty &&
                !_unreadOnly &&
                !_searching)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  strings.localOnly,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            if (groups != null && groups.damaged > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  strings.groupsDamaged,
                  style: TextStyle(color: colors.error),
                ),
              ),
            Expanded(
              child: GestureDetector(
                key: tabs && !_searching
                    ? const ValueKey('conversation-tab-swipe-area')
                    : null,
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: tabs && !_searching
                    ? (_) => _tabSwipeDistance = 0
                    : null,
                onHorizontalDragUpdate: tabs && !_searching
                    ? (details) =>
                          _tabSwipeDistance += details.primaryDelta ?? 0
                    : null,
                onHorizontalDragEnd: tabs && !_searching
                    ? _onTabSwipeEnd
                    : null,
                // A short slide makes the list change feel continuous with the swipe.
                child: AnimatedSwitcher(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : MediaQuery.of(context).reduceMotion
                      ? const Duration(milliseconds: 140)
                      : const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: _tabContentTransition,
                  child: ClipRect(
                    key: tabs
                        ? ValueKey(
                            _showGroups
                                ? 'group-tab-content'
                                : 'personal-tab-content',
                          )
                        : null,
                    child: model.loadingConversations
                        ? const Center(child: CircularProgressIndicator())
                        : model.conversationsFailed
                        ? Center(
                            child: ChatLoadError(
                              message: strings.chatsLoadError,
                              retry: model.loadConversations,
                            ),
                          )
                        : _unreadOnly && _query.isEmpty && listItems.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.mark_chat_read_outlined,
                                    size: 40,
                                    color: colors.onSurfaceVariant,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    strings.chatsUnreadEmpty,
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.titleMedium,
                                  ),
                                  const SizedBox(height: 8),
                                  TextButton(
                                    onPressed: () => setState(() {
                                      _unreadOnly = false;
                                    }),
                                    child: Text(strings.chatsShowAll),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : _query.isNotEmpty && listItems.isEmpty
                        ? Center(
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.search_off_rounded,
                                    size: 40,
                                    color: colors.onSurfaceVariant,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    strings.messageSearchEmpty,
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.titleMedium,
                                  ),
                                  TextButton(
                                    onPressed: _clearSearch,
                                    child: Text(strings.clear),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : visibleGroupsEmpty
                        ? Center(
                            child: !groups.on
                                ? Text(
                                    strings.groupsOff,
                                    textAlign: TextAlign.center,
                                  )
                                : widget.onNewGroup != null
                                ? FilledButton.icon(
                                    onPressed: widget.onNewGroup,
                                    icon: const Icon(Icons.group_add_outlined),
                                    label: Text(strings.groupNew),
                                  )
                                : Text(
                                    strings.groupTabEmpty,
                                    textAlign: TextAlign.center,
                                  ),
                          )
                        : visiblePersonalEmpty
                        ? _emptyChats(context, strings, theme, colors)
                        : peers.isEmpty &&
                              groupChats.isEmpty &&
                              local.isEmpty &&
                              pending == 0
                        ? _emptyChats(context, strings, theme, colors)
                        : ListView.builder(
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            itemCount: listItems.length,
                            itemBuilder: (context, index) => listItems[index](),
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String label, Key key) {
    final theme = Theme.of(context);
    return Padding(
      key: key,
      padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 12, 4),
      child: Text(
        label,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _GroupInviteCard extends StatefulWidget {
  const _GroupInviteCard({
    super.key,
    required this.invite,
    required this.inviter,
    required this.onAccept,
    required this.onDecline,
  });

  final GroupInvite invite;
  final String inviter;
  final Future<void> Function()? onAccept;
  final Future<void> Function()? onDecline;

  @override
  State<_GroupInviteCard> createState() => _GroupInviteCardState();
}

class _GroupInviteCardState extends State<_GroupInviteCard> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _run(Future<void> Function()? action) async {
    if (action == null || _busy) return;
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

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final invite = widget.invite;
    return Card(
      key: ValueKey('invite-card-${invite.id}'),
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GroupInviteAvatar(invite: invite, radius: 27),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        invite.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        strings.groupInvitedBy(widget.inviter),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (invite.about.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                invite.about.trim(),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ],
            const SizedBox(height: 8),
            Text(
              strings.groupMembers(invite.members),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            if (_failed) ...[
              const SizedBox(height: 8),
              Text(
                strings.groupActionError,
                style: TextStyle(color: colors.error),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('invite-decline'),
                    onPressed: _busy || widget.onDecline == null
                        ? null
                        : () => _run(widget.onDecline),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                    ),
                    child: Text(strings.groupDecline),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('invite-accept'),
                    onPressed: _busy || widget.onAccept == null
                        ? null
                        : () => _run(widget.onAccept),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 44),
                    ),
                    child: Text(strings.groupJoin),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
