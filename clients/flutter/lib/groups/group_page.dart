import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/composer_style.dart';

import 'package:path/path.dart' as path;

import '../chat/conversation_preferences.dart';
import '../chat/message_bubble.dart';
import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../media/gif_sheet.dart';
import '../media/media_controller.dart';
import '../media/media_files.dart';
import '../media/picture_sizes.dart';
import '../media/video_editor.dart';
import '../media/video_page.dart';
import '../media/voice.dart';
import '../media/voice_composer.dart';
import '../media/voice_message.dart';
import '../messenger/contact_composer.dart';
import '../messenger/contact_history.dart';
import '../messenger/file_message.dart';
import '../messenger/file_transfer_files.dart';
import '../messenger/link_card.dart';
import '../messenger/message_actions.dart';
import '../messenger/message_notifier.dart';
import '../messenger/message_selection.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/pinned_message_banner.dart';
import '../messenger/profile_dialog.dart';
import '../peer/native_peer_api.dart';
import '../peer/peer_message_store.dart';
import '../peer/peer_notifications.dart';
import '../pictures/album_page.dart';
import '../pictures/picture_editor.dart';
import '../stickers/sticker_packs.dart';
import '../stickers/sticker_motion.dart';
import '../stickers/sticker_message.dart';
import '../stickers/sticker_pack_preview.dart';
import '../stickers/sticker_sheet.dart';
import '../wallpaper/wallpaper_page.dart';
import '../wallpaper/chat_wallpapers.dart';
import 'group_details_page.dart';
import 'group_mentions.dart';
import 'group_models.dart';
import 'group_person.dart';
import 'group_poll.dart';
import 'group_text.dart';
import 'groups.dart';
import '../chat/haptics.dart';

/// A conversation of several people.
class GroupPage extends StatefulWidget {
  const GroupPage({
    super.key,
    required this.hub,
    required this.group,
    required this.preferences,
    this.notifications,
    required this.onGone,
    required this.onOpenPeer,
    required this.onOpenGroup,
    this.onBack,
    this.back,
  });

  final MessengerHub hub;
  final String group;
  final ConversationPreferences preferences;
  final PeerNotifications? notifications;

  /// The group was left or removed.
  final VoidCallback onGone;
  final void Function(String peer, PeerMessage? message) onOpenPeer;
  final ValueChanged<String> onOpenGroup;
  final VoidCallback? onBack;
  final BackGuard? back;

  @override
  State<GroupPage> createState() => _GroupPageState();
}

class _GroupPageState extends State<GroupPage> {
  Groups get _groups => widget.hub.groups;
  late final _peer = GroupFileRef.peerOf(widget.group);
  late final _voice = VoiceComposer(widget.hub, _peer);
  late final _draftKey = ConversationPreferences.groupKey(widget.group);
  final _draft = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  /// The newest first.
  var _posts = <GroupPost>[];

  /// Events of the messages that are selected.
  final _selected = <String>{};
  GroupDetails? _details;
  var _mentions = GroupMentions(const []);
  StreamSubscription<String>? _changes;
  late final AppLifecycleListener _lifecycle;
  Timer? _typingIdle;
  bool _typing = false;
  GroupPost? _replyTo;
  GroupPost? _editing;
  String? _beforeEditing;
  bool _more = false;
  bool _loading = false;
  bool _failed = false;
  bool _busy = false;
  bool _sending = false;
  bool _away = false;
  int _reloads = 0;
  bool _reloading = false;
  bool _reloadAgain = false;
  bool _covered = false;
  bool _historyInitialized = false;
  final _stickerEntrances = StickerEntranceTracker();
  ({DateTime time, Set<String> ids})? _latestBoundary;

  /// A message in the middle of what is shown, or null at the end.
  String? _anchor;
  String _read = '';

  @override
  void initState() {
    super.initState();
    unawaited(
      widget.hub.wallpapers.loadOne(ChatWallpapers.groupKey(widget.group)),
    );
    _changes = _groups.changed
        .where((group) => group == widget.group || group.isEmpty)
        .listen((_) => unawaited(_reload()));
    _lifecycle = AppLifecycleListener(onResume: _markRead);
    _draft.addListener(_onDraft);
    _scroll.addListener(_onScroll);
    unawaited(_restoreDraft());
    unawaited(_reload());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Messages that came while a sheet or another page covered the chat.
    final covered = ModalRoute.of(context)?.isCurrent == false;
    if (_covered && !covered) _markRead();
    _covered = covered;
  }

  @override
  void dispose() {
    widget.back?.cancel = null;
    unawaited(widget.hub.voice.stop());
    unawaited(_voice.close());
    _typingIdle?.cancel();
    if (_typing) _sendTyping(false);
    unawaited(_changes?.cancel());
    _lifecycle.dispose();
    _draft.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _try(Future<void> Function() action) async {
    final strings = AppLocalizations.of(context);
    try {
      await action();
    } catch (_) {
      _notice(strings.groupActionError);
    }
  }

  Future<void> _restoreDraft() async {
    try {
      final saved = await widget.preferences.draft(_draftKey);
      if (mounted && _draft.text.isEmpty && _editing == null) {
        _draft.text = saved;
      }
    } catch (_) {
      // Only a convenience.
    }
  }

  void _onDraft() {
    final active = _draft.text.trim().isNotEmpty && _editing == null;
    _typingIdle?.cancel();
    if (active) {
      _typingIdle = Timer(const Duration(seconds: 4), () {
        if (_typing) _sendTyping(false);
        _typing = false;
      });
    }
    if (!active && !_typing) return;
    _typing = active;
    _sendTyping(active);
  }

  void _sendTyping(bool on) => unawaited(
    _groups
        .run(widget.group, 'typing', {'on': on})
        .then<void>((_) {}, onError: (Object _) {}),
  );

  /// What is shown may have changed in any place.
  Future<void> _reload({bool reset = false}) async {
    if (_reloading && !reset) {
      _reloadAgain = true;
      return;
    }
    _reloading = true;
    final run = ++_reloads;
    try {
      final details = await _groups.details(widget.group);
      final wanted = reset ? 0 : _posts.length;
      final List<GroupPost> posts;
      bool more;
      if (_anchor case final anchor?) {
        final page = await _groups.around(widget.group, anchor);
        posts = page.posts;
        more = page.more;
      } else {
        var page = await _groups.posts(widget.group);
        posts = [...page.posts];
        while (page.more && posts.length < wanted) {
          page = await _groups.posts(
            widget.group,
            before: posts.first.id,
            limit: 100,
          );
          posts.insertAll(0, page.posts);
        }
        more = page.more;
      }
      if (!mounted || run != _reloads) return;
      if (_anchor == null || reset) {
        final previous = {for (final post in _posts) post.id: post};
        for (final post in posts) {
          final old = previous[post.id];
          final wasVisibleSticker =
              old != null && _isSticker(old) && !old.waiting;
          final recent =
              DateTime.now().difference(post.time).abs() <=
              const Duration(seconds: 5);
          final boundary = _latestBoundary;
          final newerThanBoundary =
              boundary != null &&
              (post.time.isAfter(boundary.time) ||
                  (post.time.isAtSameMomentAs(boundary.time) &&
                      !boundary.ids.contains(post.id)));
          if (!wasVisibleSticker &&
              _isSticker(post) &&
              !post.waiting &&
              ((old != null && _historyInitialized) ||
                  recent ||
                  newerThanBoundary)) {
            _stickerEntrances.queue(post.id);
          }
        }
      }
      _historyInitialized = true;
      setState(() {
        _details = details;
        _mentions = GroupMentions(details.people.map((p) => p.name));
        _posts = posts.reversed.toList();
        _more = more;
        _failed = false;
        _keepSelected();
      });
      _markRead();
    } catch (_) {
      if (mounted && run == _reloads) setState(() => _failed = true);
    } finally {
      if (run == _reloads) {
        _reloading = false;
        if (_reloadAgain && mounted) {
          _reloadAgain = false;
          unawaited(_reload());
        }
      }
    }
  }

  Future<void> _older() async {
    if (_loading || _posts.isEmpty) return;
    final last = _posts.last.id;
    setState(() => _loading = true);
    try {
      final page = await _groups.posts(widget.group, before: last, limit: 60);
      if (!mounted || _posts.isEmpty || _posts.last.id != last) return;
      setState(() {
        _posts = [..._posts, ...page.posts.reversed];
        _more = page.more;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _markRead() {
    if (!mounted ||
        _anchor != null ||
        _away ||
        ModalRoute.of(context)?.isCurrent == false ||
        !inForeground(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    final last = _posts.where((post) => !post.waiting).firstOrNull;
    if (last == null || last.id == _read) return;
    _read = last.id;
    unawaited(
      _groups
          .read(widget.group, last.id)
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  void _onScroll() {
    final away = _scroll.offset > 96;
    if (away == _away) return;
    if (away) _rememberLatestBoundary();
    setState(() => _away = away);
    if (!away) {
      if (_anchor == null) _latestBoundary = null;
      _markRead();
    }
  }

  void _rememberLatestBoundary() {
    if (_latestBoundary != null) return;
    GroupPost? newest;
    for (final post in _posts) {
      if (newest == null || post.time.isAfter(newest.time)) newest = post;
    }
    if (newest == null) return;
    _latestBoundary = (
      time: newest.time,
      ids: {
        for (final post in _posts)
          if (post.time == newest.time) post.id,
      },
    );
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _latest() async {
    if (_anchor != null) {
      setState(() => _anchor = null);
      await _reload(reset: true);
    }
    if (mounted) {
      _latestBoundary = null;
      _scrollToEnd();
    }
  }

  Future<void> _jumpTo(String event) async {
    final strings = AppLocalizations.of(context);
    try {
      final page = await _groups.around(widget.group, event);
      if (!mounted) return;
      _rememberLatestBoundary();
      ++_reloads;
      _reloading = false;
      setState(() {
        _anchor = event;
        _posts = page.posts.reversed.toList();
        _more = page.more;
        _keepSelected();
      });
    } catch (_) {
      _notice(strings.messageUnavailable);
    }
  }

  Future<void> _search() async {
    final found = await showGroupSearch(context, _groups, widget.group);
    if (found != null && mounted) await _jumpTo(found);
  }

  Future<void> _openDetails() async {
    final result = await Navigator.of(context).push<GroupDetailsResult>(
      MaterialPageRoute(
        builder: (_) => GroupDetailsPage(
          hub: widget.hub,
          group: widget.group,
          notifications: widget.notifications,
        ),
      ),
    );
    await _follow(result);
  }

  Future<void> _openPerson(String fingerprint, String name) async => _follow(
    await showGroupPerson(
      context,
      hub: widget.hub,
      group: widget.group,
      fingerprint: fingerprint,
      name: name,
    ),
  );

  Future<void> _follow(GroupDetailsResult? result) async {
    if (!mounted) return;
    switch (result) {
      case GroupIsGone():
        widget.onGone();
      case OpenPeer(:final peer, :final message):
        widget.onOpenPeer(peer, message);
      case OpenGroup(:final group):
        widget.onOpenGroup(group);
      case OpenPost(:final event):
        await _jumpTo(event);
      case null:
        unawaited(_reload());
    }
  }

  // --- writing ---

  void _startReply(GroupPost post) {
    if (post.waiting || post.deleted || !(_details?.canPost ?? false)) return;
    if (_editing != null) _endEditing();
    setState(() => _replyTo = post);
    _focus.requestFocus();
  }

  void _endEditing() {
    setState(() => _editing = null);
    _draft.text = _beforeEditing ?? '';
    _beforeEditing = null;
  }

  Future<void> _send() async {
    final strings = AppLocalizations.of(context);
    final submitted = _draft.text;
    final text = submitted.trim();
    if (text.isEmpty || _sending) return;
    _sending = true;
    try {
      final editing = _editing;
      if (editing != null) {
        await _groups.run(widget.group, 'edit', {
          'event': editing.id,
          'text': text,
        });
        if (mounted && _editing == editing) _endEditing();
      } else {
        await _groups.sendText(widget.group, text, replyTo: _replyTo?.id ?? '');
        widget.preferences.clearDraftIf(_draftKey, submitted);
        Haptics.done();
        if (!mounted) return;
        setState(() => _replyTo = null);
        if (_draft.text == submitted) _draft.clear();
        await _latest();
      }
    } catch (_) {
      _notice(strings.peerSendError);
    } finally {
      _sending = false;
    }
  }

  Future<void> _file(Future<void> Function() run) async {
    setState(() => _busy = true);
    final strings = AppLocalizations.of(context);
    try {
      await run();
    } on PeerFailure catch (failure) {
      _notice(
        failure.code == 'attachmentSize'
            ? strings.attachmentSizeError
            : strings.attachmentError,
      );
    } catch (_) {
      _notice(strings.attachmentError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static bool _editable(String name) => const [
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.bmp',
  ].contains(path.extension(name).toLowerCase());

  Future<Json> _drawn(Uint8List png, String name) async => {
    'data': base64Of(
      await widget.hub.engine.encodePicture(png, PictureFormat.photo),
    ),
    'name': '${path.basenameWithoutExtension(name)}.jpg',
  };

  Future<void> _attach({String mimeType = '*/*'}) async {
    final sources = await chooseFiles(mimeType: mimeType);
    try {
      if (sources.isEmpty || !mounted) return;
      if (sources.length == 1) {
        await _attachOne(sources.single);
        return;
      }
      final album = [
        for (final source in sources)
          if (_editable(source.name) || isVideoName(source.name)) source,
      ].take(10).toList();
      if (album.length > 1) {
        final draft = await Navigator.push<AlbumDraft>(
          context,
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => AlbumPage(files: album, captionHelper: _mentionsIn),
          ),
        );
        if (draft == null) return;
        await _groups.sendFiles(widget.group, [
          for (final item in draft.items)
            item.png == null
                ? {'path': item.file.path, 'name': item.file.name}
                : await _drawn(item.png!, item.file.name),
        ], caption: draft.caption);
      }
      for (final source in sources) {
        if (album.length > 1 && album.contains(source)) continue;
        await _groups.sendFiles(widget.group, [
          {'path': source.path, 'name': source.name},
        ]);
      }
    } finally {
      for (final source in sources) {
        await source.discard();
      }
    }
  }

  /// Members to mention in the caption of a file.
  Widget _mentionsIn(TextEditingController caption, FocusNode focus) =>
      MentionSuggestions(
        hub: widget.hub,
        draft: caption,
        people: _details?.people ?? const [],
        onChosen: focus.requestFocus,
      );

  Future<void> _attachOne(ChosenFile source) async {
    final whole = [
      {'path': source.path, 'name': source.name},
    ];
    if (isVideoName(source.name)) {
      final size = await File(source.path).length();
      if (!mounted) return;
      final choice = await editVideo(
        context,
        engine: widget.hub.engine,
        path: source.path,
        name: source.name,
        size: size,
        captionHelper: _mentionsIn,
      );
      if (choice == null) return;
      final (:caption, :draft, oneTime: _) = choice;
      if (draft == null) {
        await _groups.sendFiles(widget.group, whole, caption: caption);
        return;
      }
      try {
        final meta = await widget.hub.engine.prepareDraft(
          draft,
          '${path.basenameWithoutExtension(source.name)}.mp4',
          MessengerHub.newMessageId(),
        );
        await _groups.sendStored(widget.group, meta, caption: caption);
      } finally {
        await widget.hub.engine.closeMedia(draft);
      }
      return;
    }
    final file = File(source.path);
    if (_editable(source.name) && await file.length() <= 40 * 1024 * 1024) {
      final data = await file.readAsBytes();
      if (!mounted) return;
      try {
        await editPicture(
          context,
          data,
          mayKeepOriginal: true,
          action: AppLocalizations.of(context).peerSend,
          captionHelper: _mentionsIn,
          use: (edited) async {
            await _groups.sendFiles(
              widget.group,
              edited.original
                  ? whole
                  : [
                      await _drawn(
                        await edited.render(edited.high ? 2048 : 1280),
                        source.name,
                      ),
                    ],
              caption: edited.caption,
            );
            return true;
          },
        );
        return;
      } on FormatException {
        // Not a picture after all.
      }
    }
    await _groups.sendFiles(widget.group, whole);
  }

  Future<void> _sticker() async {
    final choice = await chooseSticker(context, widget.hub);
    if (choice != null && mounted) await _sendSticker(choice);
  }

  Future<void> _gif() async {
    final gifs = widget.hub.gifs;
    final gif = await chooseSavedGif(context, gifs);
    if (gif == null || !mounted) return;
    final data = await gifs.picture(gif);
    if (data == null) throw const PeerFailure('attachmentError');
    final meta = await widget.hub.engine.prepareData(
      data,
      'animation.gif',
      MessengerHub.newMessageId(),
    );
    await _groups.sendStored(widget.group, meta);
  }

  Future<void> _sendSticker(StickerChoice choice) async {
    final id = MessengerHub.newMessageId();
    final stickers = widget.hub.stickers;
    late final String meta;
    try {
      meta = choice.builtin == null
          ? await stickers.prepare(
              choice.pack!,
              choice.sticker!,
              widget.hub.fingerprint,
              id,
            )
          : await stickers.prepareBuiltin(choice.builtin!, id);
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).peerSendError);
      return;
    }
    try {
      final event = await _groups.sendStoredWithId(widget.group, meta);
      if (event.isNotEmpty) _stickerEntrances.queue(event);
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).peerSendError);
      return;
    }
    await _reload();
    try {
      await stickers.remember(choice);
    } catch (_) {
      // Sending succeeded; a failed recent-sticker update must not report it
      // as a failed send or interrupt the newly queued entrance.
    }
  }

  Future<void> _poll() async {
    final poll = await askForPoll(context);
    if (poll == null) return;
    await _try(() async {
      await _groups.run(widget.group, 'poll', {
        'text': poll.question,
        'options': poll.options,
        'on': poll.anonymous,
      });
      await _latest();
    });
  }

  void _voiceError(Object error) {
    final strings = AppLocalizations.of(context);
    _notice(
      error is MicrophoneDenied ? strings.voiceDenied : strings.mediaError,
    );
  }

  // --- showing ---

  String _name(GroupPost post) => _groups.nameOf(post.from, post.name);

  String? _status(GroupPost post, AppLocalizations strings) {
    final parts = [
      if (post.editedBy.isNotEmpty)
        strings.groupEditedBy(post.editedBy)
      else if (post.edited)
        strings.messageEdited,
      if (post.mine && !post.deleted)
        switch (post.state) {
          GroupPostState.waiting => strings.groupWaitingKey,
          GroupPostState.sending => strings.messageQueued,
          GroupPostState.read => strings.groupReadBy(post.readBy.length),
          GroupPostState.sent || null => strings.messageDelivered,
        },
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// The place of the first whole GIF of [post], or -1.
  static int _gifAt(GroupPost post) => post.files.indexWhere(
    (file) => file.complete && file.name.toLowerCase().endsWith('.gif'),
  );

  Future<void> _actions(GroupPost post) async {
    final strings = AppLocalizations.of(context);
    final details = _details;
    if (details == null || post.waiting) return;
    final choice = await showModalBottomSheet<(String, String)>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        Widget item(String action, IconData icon, String label) => ListTile(
          key: ValueKey('group-$action'),
          leading: Icon(icon),
          title: Text(label),
          onTap: () => Navigator.pop(context, (action, '')),
        );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (details.canReact && !post.deleted)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: ReactionPicker(
                      selected: {
                        for (final reaction in post.reactions)
                          if (reaction.mine) reaction.emoji,
                      },
                      onPick: (emoji) =>
                          Navigator.pop(context, ('react', emoji)),
                    ),
                  ),
                if (!post.deleted) ...[
                  if (details.canPost)
                    item('reply', Icons.reply_rounded, strings.messageReply),
                  if (post.mayForward)
                    item(
                      'forward',
                      Icons.forward_rounded,
                      strings.messageForward,
                    ),
                  if (post.text.isNotEmpty)
                    item('copy', Icons.copy_rounded, strings.messageCopy),
                  if (_gifAt(post) >= 0)
                    item('saveGif', Icons.gif_box_outlined, strings.gifSave),
                  if (details.canPin)
                    item(
                      post.pinned ? 'unpin' : 'pin',
                      Icons.push_pin_outlined,
                      post.pinned ? strings.messageUnpin : strings.messagePin,
                    ),
                  if (post.canEdit && post.files.isEmpty)
                    item('edit', Icons.edit_rounded, strings.messageEdit),
                  if (post.mine && details.receipts)
                    item(
                      'readBy',
                      Icons.done_all_rounded,
                      strings.groupWhoRead,
                    ),
                  item(
                    'select',
                    Icons.check_circle_outline_rounded,
                    strings.messageSelect,
                  ),
                  if (post.canDelete)
                    item(
                      'delete',
                      Icons.delete_forever_outlined,
                      strings.messageDeleteForAll,
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (choice == null || !mounted) return;
    final (action, emoji) = choice;
    switch (action) {
      case 'react':
        Haptics.select();
        await _react(post, emoji);
      case 'reply':
        _startReply(post);
      case 'forward':
        await _forward(post);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: post.text));
        Haptics.select();
      case 'saveGif':
        await saveGif(
          context,
          widget.hub.gifs,
          () => _groups.file(widget.group, post.id, _gifAt(post)),
        );
      case 'pin' || 'unpin':
        await _try(
          () => _groups.run(widget.group, 'pin', {
            'event': post.id,
            'on': action == 'pin',
          }),
        );
      case 'edit':
        if (_editing == null) _beforeEditing = _draft.text;
        setState(() {
          _replyTo = null;
          _editing = post;
        });
        _draft.text = post.text;
        _focus.requestFocus();
      case 'select':
        _toggleSelected(post);
      case 'readBy':
        await _showReaders(post);
      case 'delete':
        await _try(
          () => _groups.run(widget.group, 'delete', {'event': post.id}),
        );
    }
  }

  void _toggleSelected(GroupPost post) {
    Haptics.select();
    setState(
      () => _selected.contains(post.id)
          ? _selected.remove(post.id)
          : _selected.add(post.id),
    );
    widget.back?.cancel = _selected.isEmpty ? null : _endSelection;
  }

  /// Drops what is not shown any more.
  void _keepSelected() {
    _selected.retainAll({
      for (final post in _posts)
        if (!post.deleted) post.id,
    });
    if (_selected.isEmpty) widget.back?.cancel = null;
  }

  void _endSelection() {
    widget.back?.cancel = null;
    if (mounted) setState(_selected.clear);
  }

  /// What is selected, the oldest first.
  List<GroupPost> get _selection => [
    for (final post in _posts.reversed)
      if (_selected.contains(post.id)) post,
  ];

  SelectionBar _selectionBar(List<GroupPost> selection) {
    final texts = [
      for (final post in selection)
        if (post.text.isNotEmpty) post.text,
    ];
    return SelectionBar(
      count: selection.length,
      onClose: _endSelection,
      onCopy: texts.isEmpty
          ? null
          : () {
              unawaited(
                Clipboard.setData(ClipboardData(text: texts.join('\n'))),
              );
              Haptics.select();
              _endSelection();
            },
      onForward: selection.every((post) => post.mayForward)
          ? () => _forwardSelected(selection)
          : null,
      onDelete: selection.every((post) => post.canDelete)
          ? () => _deleteSelected(selection)
          : null,
    );
  }

  Future<void> _forwardSelected(List<GroupPost> selection) async {
    final file = selection.any((post) => post.files.isNotEmpty);
    final to = await chooseRecipient(context, widget.hub, file: file);
    if (to == null || !mounted) return;
    _endSelection();
    // One by one: they arrive in this order.
    Future<void> run() async {
      for (final post in selection) {
        await widget.hub.forwardPost(widget.group, post, to);
      }
    }

    await (file ? _file(run) : _try(run));
  }

  Future<void> _deleteSelected(List<GroupPost> selection) async {
    final sure = await askDeleteSelected(
      context,
      selection.length,
      here: false,
      everywhere: true,
    );
    if (sure != true || !mounted) return;
    _endSelection();
    await _try(() async {
      for (final post in selection) {
        await _groups.run(widget.group, 'delete', {'event': post.id});
      }
    });
  }

  Future<void> _forward(GroupPost post) async {
    final file = post.files.isNotEmpty;
    final to = await chooseRecipient(context, widget.hub, file: file);
    if (to == null || !mounted) return;
    Future<void> run() => widget.hub.forwardPost(widget.group, post, to);
    await (file ? _file(run) : _try(run));
  }

  Future<void> _react(GroupPost post, String emoji) {
    final mine = post.reactions.any((r) => r.emoji == emoji && r.mine);
    return _try(
      () => _groups.run(widget.group, 'react', {
        'event': post.id,
        'text': emoji,
        'on': !mine,
      }),
    );
  }

  Future<void> _showReaders(GroupPost post) => showDialog<void>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(AppLocalizations.of(context).groupWhoRead),
      children: [
        for (final reader in post.readBy)
          SimpleDialogOption(
            child: Text(
              _groups.nameOf(
                reader,
                _details?.people
                        .where((p) => p.fingerprint == reader)
                        .firstOrNull
                        ?.name ??
                    '',
              ),
            ),
          ),
      ],
    ),
  );

  Widget? _body(GroupPost post) {
    if (post.deleted || post.files.isEmpty && !post.isPoll) return null;
    if (post.isPoll) {
      return GroupPollView(
        post: post,
        onVote: _details?.canPost ?? false
            ? (option) => _try(
                () => _groups.run(widget.group, 'vote', {
                  'event': post.id,
                  'option': option,
                }),
              )
            : null,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, file) in post.files.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: _attachment(post, index, file),
          ),
        if (post.files.any((file) => !file.complete))
          _DownloadBar(
            post: post,
            onChanged: (on) => _try(
              () => _groups.run(widget.group, 'download', {
                'event': post.id,
                'on': on,
              }),
            ),
          ),
        if (post.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text.rich(markedText(post.text, _mentions.of(post.text))),
          ),
      ],
    );
  }

  bool _isSticker(GroupPost post) =>
      !post.deleted &&
      post.files.length == 1 &&
      post.files.single.complete &&
      isSticker(post.files.single.name, post.files.single.size);

  bool _shouldPlayStickerEntrance(GroupPost post) =>
      _stickerEntrances.shouldPlay(post.id);

  void _markStickerEntrancePlayed(String id) {
    if (!mounted || !_stickerEntrances.shouldPlay(id)) return;
    setState(() => _stickerEntrances.markPlayed(id));
  }

  Widget _attachment(GroupPost post, int index, GroupFile file) {
    final ref = GroupFileRef(widget.group, post.id, index);
    if (!file.complete) return _FileRow(file: file);
    if (isSticker(file.name, file.size)) {
      final packId = stickerPackId(file.name);
      final installed = packId == null
          ? null
          : widget.hub.stickers.packById(packId);
      return _GroupPicture(
        key: ValueKey(ref.meta),
        id: ref.meta,
        load: () => _groups.file(widget.group, post.id, index, sticker: true),
        size: 160,
        playEntrance: _shouldPlayStickerEntrance(post),
        onEntrancePlayed: () => _markStickerEntrancePlayed(post.id),
        onOpen: (bytes) => showStickerActions(
          context: context,
          hub: widget.hub,
          bytes: bytes,
          name: file.name,
          emoji: '🙂',
          onViewPack: installed == null
              ? null
              : () async {
                  await showStickerPackPreview(
                    context: context,
                    load: () => Future.value(installed),
                    picture: widget.hub.stickers.picture,
                  );
                },
          onAsk: installed == null && !post.mine && post.from.isNotEmpty
              ? (pack) => widget.hub.engine.askStickers(post.from, pack)
              : null,
          onKeep: (key, emoji) async {
            await widget.hub.stickers.addWebP(key, bytes, emoji);
          },
        ),
        fallback: _FileRow(file: file, onSave: () => _save(post, index, file)),
      );
    }
    if (isAudioName(file.name)) {
      return VoiceMessage(
        key: ValueKey(ref.meta),
        playback: widget.hub.voice,
        peer: ref.peer,
        meta: ref.meta,
        outgoing: post.mine,
        name: isVoice(file.name, file.size) ? null : file.name,
        onFailed: () => _notice(AppLocalizations.of(context).mediaError),
      );
    }
    if (isVideoName(file.name)) {
      return VideoTile(
        key: ValueKey(ref.meta),
        unasked: decodesUnasked(outgoing: post.mine),
        poster: () =>
            widget.hub.posters.of(ref.peer, ref.meta, outgoing: post.mine),
        onOpen: () => _openVideo(post, index, file),
      );
    }
    final row = _FileRow(file: file, onSave: () => _save(post, index, file));
    if (file.size > 8 * 1024 * 1024 || !_isPicture(file.name)) return row;
    return _GroupPicture(
      key: ValueKey(ref.meta),
      id: ref.meta,
      load: () => _groups.file(widget.group, post.id, index),
      size: 280,
      onSave: () => _save(post, index, file),
      fallback: row,
    );
  }

  static bool _isPicture(String name) =>
      _editable(name) || path.extension(name).toLowerCase() == '.gif';

  Future<void> _save(GroupPost post, int index, GroupFile file) => _file(
    () => saveStoredFile(
      file.name,
      (target) => _groups.export(widget.group, post.id, index, target),
    ),
  );

  Future<void> _openVideo(GroupPost post, int index, GroupFile file) async {
    final ref = GroupFileRef(widget.group, post.id, index);
    int? handle;
    try {
      handle = await widget.hub.engine.openMedia(
        ref.peer,
        ref.meta,
        outgoing: post.mine,
      );
      if (!mounted) return;
      final opened = handle;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => VideoPage(
            title: file.name,
            open: () => MediaController.open(handle: opened, video: true),
            onSave: () => unawaited(_save(post, index, file)),
          ),
        ),
      );
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).mediaError);
    } finally {
      if (handle != null) await widget.hub.engine.closeMedia(handle);
    }
  }

  bool _sameAuthor(GroupPost post, GroupPost? neighbor) =>
      neighbor != null &&
      !post.deleted &&
      !neighbor.deleted &&
      !post.waiting &&
      !neighbor.waiting &&
      post.from.isNotEmpty &&
      post.from == neighbor.from;

  Widget _item(BuildContext context, int index) {
    final post = _posts[index];
    final entry = _entry(context, index);
    if (_selected.isEmpty || post.deleted || post.waiting) return entry;
    return SelectableMessage(
      key: ValueKey('select-${post.id}'),
      selected: _selected.contains(post.id),
      onToggle: () => _toggleSelected(post),
      child: entry,
    );
  }

  Widget _entry(BuildContext context, int index) {
    final strings = AppLocalizations.of(context);
    final post = _posts[index];
    final older = index + 1 < _posts.length ? _posts[index + 1] : null;
    final newer = index > 0 ? _posts[index - 1] : null;
    final joinsOlder = _sameAuthor(post, older);
    final joinsNewer = _sameAuthor(post, newer);
    final quote = switch (post.replyTo) {
      '' => null,
      _ when post.replyKind == 'deleted' => strings.groupDeleted,
      _ when post.replyKind.isEmpty => '…',
      _ => [
        if (post.replyName.isNotEmpty) post.replyName,
        groupPreview(
          strings,
          kind: post.replyKind,
          text: post.replyText,
          files: const [],
        ),
      ].join(': '),
    };
    final bubble = MessageBubble(
      groupStart: joinsOlder,
      groupEnd: joinsNewer,
      author: post.mine || joinsOlder ? null : _name(post),
      onAuthor: post.from.isEmpty
          ? null
          : () => _openPerson(post.from, post.name),
      text: post.deleted ? strings.groupDeleted : post.text,
      marks: post.deleted ? const [] : _mentions.of(post.text),
      outgoing: post.mine,
      time: post.time,
      quote: post.deleted ? null : quote,
      onQuote: post.replyTo.isEmpty ? null : () => _jumpTo(post.replyTo),
      chips: [
        for (final reaction in post.reactions)
          (
            emoji: reaction.emoji,
            count: reaction.by.length,
            mine: reaction.mine,
          ),
      ],
      onReaction: post.deleted
          ? null
          : (emoji) => unawaited(_react(post, emoji)),
      status: _status(post, strings),
      body: _body(post),
      below: post.deleted
          ? null
          : LinkCard.of(
              widget.hub,
              post.text,
              torOnly: _details?.torOnly ?? true,
            ),
      plain: _isSticker(post) && !post.deleted,
      onActions: () => _actions(post),
    );
    return SwipeReply(
      key: ValueKey(post.id),
      highlighted: post.id == _anchor,
      outgoing: post.mine,
      onReply: () => _startReply(post),
      child: post.mine || post.from.isEmpty
          ? bubble
          : Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                SizedBox(
                  width: 34,
                  child: joinsNewer
                      ? null
                      : Padding(
                          padding: EdgeInsets.only(bottom: joinsOlder ? 1 : 4),
                          child: _AuthorAvatar(
                            hub: widget.hub,
                            fingerprint: post.from,
                            name: _name(post),
                            onTap: () => _openPerson(post.from, post.name),
                          ),
                        ),
                ),
                const SizedBox(width: 6),
                Expanded(child: bubble),
              ],
            ),
    );
  }

  Widget _composer(AppLocalizations strings, GroupDetails details) {
    if (!details.canPost && !(details.row.state == GroupState.joining)) {
      return _Bar(_whyNot(strings, details));
    }
    if (details.row.state == GroupState.joining) {
      return _Bar(strings.groupJoining);
    }
    return Column(
      children: [
        if (_editing == null && details.canMedia)
          StickerSuggestions(
            packs: widget.hub.stickers,
            draft: _draft,
            onChosen: (choice, {required whole}) => _file(() async {
              final submitted = _draft.text;
              await _sendSticker(choice);
              if (whole && mounted && _draft.text == submitted) _draft.clear();
            }),
          ),
        MentionSuggestions(
          hub: widget.hub,
          draft: _draft,
          people: details.people,
          onChosen: () {
            if (_editing == null) {
              widget.preferences.updateDraft(_draftKey, _draft.text);
            }
            _focus.requestFocus();
          },
        ),
        if (_editing ?? _replyTo case final target?)
          ListTile(
            key: const ValueKey('group-target'),
            dense: true,
            leading: Icon(
              _editing != null ? Icons.edit_rounded : Icons.reply_rounded,
            ),
            title: Text(
              '${_name(target)}: ${groupPreview(strings, kind: target.kind, text: target.text, files: target.files)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              tooltip: strings.cancel,
              onPressed: () {
                if (_editing != null) _endEditing();
                setState(() => _replyTo = null);
              },
              icon: const Icon(Icons.close_rounded),
            ),
          ),
        ContactComposer(
          draft: _draft,
          focus: _focus,
          voice: _voice,
          editing: _editing != null,
          busy: _busy,
          onChanged: (text) {
            if (_editing == null) {
              widget.preferences.updateDraft(_draftKey, text);
            }
          },
          onSend: _send,
          onVoiceError: _voiceError,
          onVoiceShort: () => _notice(strings.voiceShort),
          onSticker: _busy || !details.canMedia ? null : () => _file(_sticker),
          onAttach: _busy || !details.canMedia ? null : () => _file(_attach),
          onGallery: _busy || !details.canMedia
              ? null
              : () => _file(() => _attach(mimeType: 'image/*')),
          onVideo: _busy || !details.canMedia
              ? null
              : () => _file(() => _attach(mimeType: 'video/*')),
          onFile: _busy || !details.canMedia ? null : () => _file(_attach),
          onGif: _busy || !details.canMedia ? null : () => _file(_gif),
          onPoll: _poll,
        ),
      ],
    );
  }

  String _whyNot(AppLocalizations strings, GroupDetails details) =>
      switch (details.row.state) {
        GroupState.left => strings.groupIsLeft,
        GroupState.banned => strings.groupIsBanned,
        GroupState.frozen => strings.groupIsFrozen,
        GroupState.broken => strings.groupIsBroken,
        GroupState.active || GroupState.joining => strings.groupNoPosting,
      };

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_groups, widget.hub]),
      builder: (context, _) {
        final row = _groups.row(widget.group);
        final details = _details;
        final typing = _groups.typing(widget.group);
        final pinned = details?.pinned ?? '';
        final selection = _selection;
        return Scaffold(
          appBar: selection.isNotEmpty
              ? _selectionBar(selection)
              : AppBar(
                  titleSpacing: widget.onBack == null ? null : 4,
                  leadingWidth: widget.onBack == null ? null : 48,
                  leading: widget.onBack == null
                      ? null
                      : BackButton(onPressed: widget.onBack),
                  title: InkWell(
                    key: const ValueKey('group-title'),
                    onTap: details == null ? null : _openDetails,
                    child: Row(
                      children: [
                        GroupAvatar(groups: _groups, row: row ?? details?.row),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                (row ?? details?.row)?.title ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                typing.isNotEmpty
                                    ? strings.groupTyping(
                                        typing.take(3).join(', '),
                                      )
                                    : strings.groupMembers(
                                        (row ?? details?.row)?.members ?? 0,
                                      ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    IconButton(
                      key: const ValueKey('group-search'),
                      tooltip: strings.messageSearch,
                      onPressed: _search,
                      icon: const Icon(Icons.search_rounded),
                    ),
                    IconButton(
                      key: const ValueKey('group-info'),
                      tooltip: strings.groupInfo,
                      onPressed: details == null ? null : _openDetails,
                      icon: const Icon(Icons.info_outline_rounded),
                    ),
                  ],
                ),
          body: ListenableBuilder(
            listenable: widget.hub.wallpapers,
            builder: (context, _) {
              final localKey = ChatWallpapers.groupKey(widget.group);
              final local = widget.hub.wallpapers.of(localKey);
              final useLocal = local.own;
              final current = useLocal
                  ? local
                  : ChatWallpaper(
                      meta: details?.wallpaper ?? '',
                      dim: details?.dim ?? 0,
                      blur: details?.blur ?? false,
                    );
              return FutureBuilder(
                future: current.meta.isEmpty
                    ? null
                    : useLocal
                    ? widget.hub.wallpapers.picture(localKey)
                    : _groups.picture(
                        widget.group,
                        current.meta,
                        wallpaper: true,
                      ),
                builder: (context, wallpaper) => WallpaperBackground(
                  picture: current.meta.isEmpty ? null : wallpaper.data,
                  dim: current.dim,
                  blur: current.blur,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: conversationWidth,
                      ),
                      child: Column(
                        children: [
                          if (pinned.isNotEmpty)
                            PinnedMessageBanner(
                              key: const ValueKey('group-pinned'),
                              preview: _pinnedText(strings, pinned),
                              onTap: () => _jumpTo(pinned),
                            ),
                          if (details != null && details.waiting > 0)
                            _Bar(strings.groupWaiting(details.waiting)),
                          if (_failed)
                            TextButton(
                              onPressed: _reload,
                              child: Text(strings.peerHistoryError),
                            ),
                          Expanded(
                            child: ContactHistory(
                              controller: _scroll,
                              itemCount: _posts.length,
                              itemBuilder: _item,
                              hasMore: _more,
                              onOlder: _loading ? null : _older,
                              onLatest: _anchor != null || _away
                                  ? _latest
                                  : null,
                              unread: row?.unread ?? 0,
                            ),
                          ),
                          if (details != null)
                            Material(
                              color: Theme.of(context).colorScheme.surface,
                              child: SafeArea(
                                top: false,
                                child: Column(
                                  children: [
                                    const Divider(height: 1),
                                    _composer(strings, details),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  String _pinnedText(AppLocalizations strings, String pinned) {
    final post = _posts.where((post) => post.id == pinned).firstOrNull;
    return post == null
        ? strings.messagePin
        : groupPreview(
            strings,
            kind: post.kind,
            text: post.text,
            files: post.files,
          );
  }
}

/// One line instead of the composer.
class _Bar extends StatelessWidget {
  const _Bar(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    color: Theme.of(context).colorScheme.surface,
    padding: const EdgeInsets.all(14),
    child: Text(text, textAlign: TextAlign.center),
  );
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.file, this.onSave});

  final GroupFile file;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(Icons.insert_drive_file_outlined),
      const SizedBox(width: 8),
      Flexible(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            Text(
              fileSizeText(file.size),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      if (onSave != null)
        IconButton(
          tooltip: AppLocalizations.of(context).attachmentSave,
          onPressed: onSave,
          icon: const Icon(Icons.download_rounded),
        ),
    ],
  );
}

class _DownloadBar extends StatelessWidget {
  const _DownloadBar({required this.post, required this.onChanged});

  final GroupPost post;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    if (!post.fetching) {
      return TextButton.icon(
        key: ValueKey('download-${post.id}'),
        onPressed: () => onChanged(true),
        icon: const Icon(Icons.download_rounded),
        label: Text(strings.groupDownload),
      );
    }
    final size = post.files.fold(0, (sum, file) => sum + file.size);
    final have = post.files.fold(0, (sum, file) => sum + file.have);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 120,
          child: LinearProgressIndicator(
            value: size == 0 ? null : have / size,
            semanticsLabel: strings.attachmentReceiving,
          ),
        ),
        TextButton(
          onPressed: () => onChanged(false),
          child: Text(strings.cancel),
        ),
      ],
    );
  }
}

class _GroupPicture extends StatefulWidget {
  const _GroupPicture({
    super.key,
    required this.id,
    required this.load,
    required this.size,
    required this.fallback,
    this.onSave,
    this.onOpen,
    this.playEntrance = false,
    this.onEntrancePlayed,
  });

  final String id;
  final Future<Uint8List?> Function() load;
  final double size;
  final Widget fallback;
  final VoidCallback? onSave;
  final Future<void> Function(Uint8List bytes)? onOpen;
  final bool playEntrance;
  final VoidCallback? onEntrancePlayed;

  @override
  State<_GroupPicture> createState() => _GroupPictureState();
}

class _GroupPictureState extends State<_GroupPicture> {
  late final Future<Uint8List?> _bytes = _load();
  bool _imageReady = false;
  bool _imageReadyScheduled = false;
  bool _imageFailed = false;
  late bool _animate = widget.playEntrance;

  @override
  void didUpdateWidget(covariant _GroupPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    _animate = widget.playEntrance;
  }

  late final _shown = ShownPictures.of(widget.id);

  Future<Uint8List?> _load() async {
    if (_shown case final bytes?) return bytes;
    final bytes = await widget.load();
    if (bytes != null) {
      await PictureSizes.learn(widget.id, bytes);
      ShownPictures.keep(widget.id, bytes);
    }
    return bytes;
  }

  Size get _box => Size(widget.size * 1.3, widget.size);

  void _onImageFrame() {
    if (_imageReady || _imageReadyScheduled) return;
    _imageReadyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _imageReady = true);
    });
  }

  void _onImageError() {
    if (_imageFailed) return;
    _imageFailed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onEntrancePlayed?.call();
      setState(() {});
    });
  }

  Future<void> _open(Uint8List bytes) {
    final onOpen = widget.onOpen;
    if (onOpen != null) return onOpen(bytes);
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                maxScale: 6,
                child: Center(child: Image.memory(bytes, cacheWidth: 2048)),
              ),
            ),
            SafeArea(
              child: Row(
                children: [
                  IconButton(
                    tooltip: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                  if (widget.onSave case final save?)
                    IconButton(
                      tooltip: AppLocalizations.of(context).attachmentSave,
                      onPressed: save,
                      icon: const Icon(Icons.download_rounded),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    initialData: _shown,
    builder: (context, snapshot) {
      // Known from before, the size is kept while it loads again.
      final shown = PictureSizes.shown(widget.id, _box);
      final bytes = snapshot.data;
      if (bytes == null) {
        if (snapshot.connectionState == ConnectionState.done) {
          if (widget.playEntrance) _onImageError();
          return widget.fallback;
        }
        return shown == null
            ? SizedBox.square(dimension: widget.size / 2)
            : SizedBox.fromSize(size: shown);
      }
      final image = Image.memory(
        bytes,
        // Decoded at the shown size, whatever size the sender claims.
        cacheWidth: (widget.size * 1.3 * MediaQuery.devicePixelRatioOf(context))
            .ceil(),
        fit: BoxFit.contain,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (frame != null || wasSynchronouslyLoaded) _onImageFrame();
          return child;
        },
        errorBuilder: (_, _, _) {
          if (widget.playEntrance) _onImageError();
          return widget.fallback;
        },
      );
      final child = _animate && !_imageFailed
          ? StickerMotion(
              playOnce: widget.playEntrance,
              ready: _imageReady,
              onPlayed: widget.onEntrancePlayed,
              child: image,
            )
          : image;
      return GestureDetector(
        onTap: () => _open(bytes),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: shown == null
                ? BoxConstraints(maxHeight: _box.height, maxWidth: _box.width)
                : BoxConstraints.tight(shown),
            child: child,
          ),
        ),
      );
    },
  );
}

/// The picture of a group, or its initial.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({
    super.key,
    required this.groups,
    required this.row,
    this.radius = 20,
  });

  final Groups groups;
  final GroupRow? row;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final row = this.row;
    return FutureBuilder(
      future: row == null ? null : groups.picture(row.id, row.avatar),
      builder: (context, snapshot) => ProfileAvatar(
        name: row?.title ?? '',
        avatar: row == null || row.avatar.isEmpty ? null : snapshot.data,
        radius: radius,
      ),
    );
  }
}

/// The picture of who wrote a message in a group: theirs if they are a
/// contact, their initial otherwise.
class _AuthorAvatar extends StatelessWidget {
  const _AuthorAvatar({
    required this.hub,
    required this.fingerprint,
    required this.name,
    required this.onTap,
  });

  final MessengerHub hub;
  final String fingerprint;
  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: hub,
    builder: (context, _) => GestureDetector(
      key: ValueKey('group-author-$fingerprint'),
      onTap: onTap,
      child: ProfileAvatar(
        name: name,
        avatar: switch (hub.thread(fingerprint)) {
          final thread? when thread.saved => thread.profile.avatar,
          _ => null,
        },
        radius: 17,
      ),
    ),
  );
}
