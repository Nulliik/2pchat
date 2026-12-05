import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../groups/group_models.dart';
import '../groups/group_page.dart';
import '../groups/group_text.dart';
import '../groups/groups.dart';
import '../l10n/app_localizations.dart';
import '../messenger/message_actions.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/presence_text.dart';
import '../messenger/profile_dialog.dart';
import '../peer/peer_routes.dart';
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
    required this.network,
    this.activePeer,
    this.groups,
    this.activeGroup,
    this.onOpenGroup,
    this.onInvite,
    this.requests = const [],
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
  final List<HubThread> network;
  final String? activePeer;
  final Groups? groups;
  final String? activeGroup;
  final ValueChanged<String>? onOpenGroup;
  final ValueChanged<GroupInvite>? onInvite;

  /// Fingerprints of strangers who found the search address.
  final List<String> requests;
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
  String _query = '';

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      _query = '';
    });
  }

  bool _matches(String title, String? preview) =>
      title.toLowerCase().contains(_query) ||
      (preview?.replaceAll('\n', ' ').toLowerCase().contains(_query) ?? false);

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
        presence: thread.presence,
        child: ProfileAvatar(name: thread.title, avatar: thread.profile.avatar),
      ),
      title: thread.title,
      preview: draft && _query.isEmpty
          ? strings.chatDraft
          : last == null || showTyping
          ? presenceText(
              context,
              presence: thread.presence,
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
    return ConversationRow(
      key: ValueKey('group-${row.id}'),
      selected: widget.wide && row.id == widget.activeGroup,
      pinned: _isGroupPinned(row),
      avatar: GroupAvatar(groups: groups, row: row),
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
        '${strings.contactRequestFrom}: ${peer.substring(0, 12)}…',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => widget.onRequest!(peer),
    );
  }

  Widget _inviteRow(BuildContext context, GroupInvite invite) {
    final strings = AppLocalizations.of(context);
    return ListTile(
      key: ValueKey('invite-${invite.id}'),
      leading: const CircleAvatar(child: Icon(Icons.group_add_outlined)),
      title: Text(strings.groupInviteTitle),
      subtitle: Text(
        strings.groupInviteFrom(
          widget.groups!.nameOf(invite.from, ''),
          invite.title,
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => widget.onInvite!(invite),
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
          if (widget.onFind != null || widget.onCreate != null) ...[
            const SizedBox(height: 20),
            if (widget.onFind case final find?)
              FilledButton.icon(
                onPressed: find,
                icon: const Icon(Icons.person_search_outlined),
                label: Text(strings.findFriend),
              ),
            if (widget.onCreate case final create?) ...[
              if (widget.onFind != null) const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: create,
                icon: const Icon(Icons.edit_square),
                label: Text(strings.newChat),
              ),
            ],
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

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final material = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final model = widget.model;
    final matched = _query.isEmpty
        ? widget.network
        : widget.network.where((thread) {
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
          if (_query.isEmpty ||
              _matches(
                row.title,
                row.last == null
                    ? null
                    : groupLastText(strings, groups, row.last!),
              ))
            row,
    ];
    final invites = _query.isEmpty
        ? groups?.invites ?? const <GroupInvite>[]
        : const <GroupInvite>[];
    final rows = [
      for (final thread in matched)
        (
          pinned: _isPinned(thread),
          time: thread.lastActivity ?? thread.last?.time,
          build: () => _peerRow(context, thread),
        ),
      for (final row in matchedGroups)
        (
          pinned: _isGroupPinned(row),
          time: row.time,
          build: () => _groupRow(context, row),
        ),
    ];
    // Contacts keep the order they come in; groups go between them by time.
    if (matchedGroups.isNotEmpty) {
      final early = DateTime.fromMillisecondsSinceEpoch(0);
      mergeSort(
        rows,
        compare: (a, b) => (b.time ?? early).compareTo(a.time ?? early),
      );
    }
    final network = [
      ...rows.where((row) => row.pinned),
      ...rows.where((row) => !row.pinned),
    ];
    final local = _query.isEmpty
        ? model.conversations
        : model.conversations.where((chat) {
            return _matches(
              chat.title ?? strings.savedMessages,
              chat.lastMessage?.body,
            );
          }).toList();
    final saved = local.where((chat) => chat.title == null).firstOrNull;
    final localChats = local.where((chat) => chat.title != null).toList();
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  ProfileAvatar(
                    name: widget.profileName,
                    avatar: widget.profileAvatar,
                    radius: 22,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.profileName.trim().isEmpty
                              ? '2PChat'
                              : widget.profileName.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        Text(
                          strings.chats,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: _searching
                        ? material.closeButtonLabel
                        : material.searchFieldLabel,
                    onPressed: _toggleSearch,
                    icon: Icon(
                      _searching ? Icons.close_rounded : Icons.search_rounded,
                    ),
                  ),
                  if (widget.onNewGroup case final create?)
                    IconButton(
                      key: const ValueKey('new-group'),
                      tooltip: strings.groupNew,
                      onPressed: create,
                      icon: const Icon(Icons.group_add_outlined),
                    ),
                  IconButton.filledTonal(
                    key: const ValueKey('new-chat'),
                    tooltip: strings.newChat,
                    onPressed: widget.onCreate,
                    icon: const Icon(Icons.edit_square),
                  ),
                ],
              ),
            ),
            if (_searching) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('conversation-search'),
                autofocus: true,
                decoration: InputDecoration(
                  labelText: material.searchFieldLabel,
                  prefixIcon: const Icon(Icons.search_rounded),
                ),
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              ),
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
            if (!_searching &&
                widget.onFind != null &&
                availablePeerRoutes.isNotEmpty) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: widget.onFind,
                icon: const Icon(Icons.person_search_outlined),
                label: Text(strings.findFriend),
              ),
            ],
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.chats,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (widget.network.isEmpty &&
                      matchedGroups.isEmpty &&
                      !_searching) ...[
                    const SizedBox(height: 4),
                    Text(
                      strings.localOnly,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (groups != null && groups.damaged > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  strings.groupsDamaged,
                  style: TextStyle(color: colors.error),
                ),
              ),
            for (final invite in invites) _inviteRow(context, invite),
            if (_query.isEmpty && widget.onRequest != null)
              for (final peer in widget.requests) _requestRow(context, peer),
            Expanded(
              child: model.loadingConversations
                  ? const Center(child: CircularProgressIndicator())
                  : model.conversationsFailed
                  ? Center(
                      child: ChatLoadError(
                        message: strings.chatsLoadError,
                        retry: model.loadConversations,
                      ),
                    )
                  : _query.isNotEmpty && network.isEmpty && local.isEmpty
                  ? Center(child: Text(strings.messageSearchEmpty))
                  : network.isEmpty && local.isEmpty
                  ? _emptyChats(context, strings, theme, colors)
                  : ListView.builder(
                      itemCount: network.length + local.length,
                      itemBuilder: (context, index) {
                        if (saved != null) {
                          if (index == 0) return _localRow(context, saved);
                          index--;
                        }
                        if (index < network.length) {
                          return network[index].build();
                        }
                        return _localRow(
                          context,
                          localChats[index - network.length],
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
