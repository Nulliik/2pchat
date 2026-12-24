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
import '../media/video_editor.dart';
import '../media/video_page.dart';
import '../media/voice.dart';
import '../media/voice_composer.dart';
import '../media/voice_message.dart';
import '../peer/native_peer_api.dart';
import '../peer/peer_attachment.dart';
import '../peer/peer_attachment_tile.dart';
import '../peer/peer_message_store.dart';
import '../peer/peer_notifications.dart';
import '../peer/peer_routes.dart';
import '../pictures/album_page.dart';
import '../pictures/picture_editor.dart';
import '../stickers/sticker_message.dart';
import '../stickers/sticker_motion.dart';
import '../stickers/sticker_pack_preview.dart';
import '../stickers/sticker_packs.dart';
import '../stickers/sticker_sheet.dart';
import '../wallpaper/wallpaper_page.dart';
import 'album_message.dart';
import 'blocked.dart';
import 'contact_chat_title.dart';
import 'contact_composer.dart';
import 'contact_details.dart';
import 'contact_history.dart';
import 'contact_menu.dart';
import 'file_message.dart';
import 'file_transfer_files.dart';
import 'link_card.dart';
import 'message_actions.dart';
import 'message_notifier.dart';
import 'message_search.dart';
import 'message_selection.dart';
import 'messenger_hub.dart';
import 'one_time_picture.dart';
import 'pinned_message_banner.dart';
import '../chat/haptics.dart';

/// A conversation with one peer. Leaving this page keeps the session; the
/// hub owns delivery and reconnects.
class ContactChatPage extends StatefulWidget {
  const ContactChatPage({
    super.key,
    required this.hub,
    required this.peer,
    required this.preferences,
    this.notifications,
    this.openAt,
    this.onBack,
    this.back,
  });

  final MessengerHub hub;
  final String peer;
  final ConversationPreferences preferences;
  final PeerNotifications? notifications;
  final VoidCallback? onBack;
  final BackGuard? back;

  /// Shown first instead of the last messages.
  final PeerMessage? openAt;

  @override
  State<ContactChatPage> createState() => _ContactChatPageState();
}

class _ContactChatPageState extends State<ContactChatPage> {
  final _draft = TextEditingController();
  final _composerFocus = FocusNode();
  final _scroll = ScrollController();
  final _messages = <PeerMessage>[];
  late final _voice = VoiceComposer(widget.hub, widget.peer);
  StreamSubscription<String>? _changes;
  StreamSubscription<String>? _fileErrors;
  late final AppLifecycleListener _lifecycle;
  PeerMessage? _replyTo;
  PeerMessage? _editing;
  PeerMessage? _pinned;

  /// Sequences of the messages that are selected.
  final _selected = <int>{};
  bool _fileBusy = false;
  bool _oneTime = false;
  int _reloads = 0;
  Timer? _typingIdle;
  bool _typing = false;
  bool _hasMore = false;
  bool _loading = false;
  bool _failed = false;
  bool _sending = false;
  final _textCountdowns = <String, int>{};
  final _textExpiryTimers = <String, Timer>{};
  final _openingOneTimeTexts = <String>{};
  final _restoringOneTimeTexts = <String>{};
  final _stickerEntrances = StickerEntranceTracker();
  bool _awayFromLatest = false;
  bool _covered = false;
  bool _showingPackPreview = false;
  int? _historyAnchor;
  int? _latestSequenceBoundary;
  int _navigation = 0;
  String? _beforeEditing;
  late final _draftKey = ConversationPreferences.peerKey(widget.peer);

  @override
  void initState() {
    super.initState();
    _changes = widget.hub.conversationChanged
        .where((peer) => peer == widget.peer)
        .listen((_) => unawaited(_reload()));
    _fileErrors = widget.hub.fileErrors
        .where((peer) => peer == widget.peer)
        .listen((_) {
          if (mounted) _notice(AppLocalizations.of(context).attachmentError);
        });
    _lifecycle = AppLifecycleListener(onResume: _markRead);
    _draft.addListener(_onDraft);
    _scroll.addListener(_onScroll);
    unawaited(_restoreDraft());
    // The previous thread can be disposed at the end of this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.hub.voice.onHeard = _playNext;
    });
    unawaited(
      _reload().then((_) async {
        if (widget.openAt case final message? when mounted) {
          await _jumpTo(message);
        }
      }),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Messages that came while a sheet or another page covered the chat.
    final covered = ModalRoute.of(context)?.isCurrent == false;
    if (_covered && !covered) _markRead();
    _covered = covered;
    if (!covered) _openRequestedPackPreview(_messages);
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _markRead() {
    if (!mounted ||
        _historyAnchor != null ||
        _awayFromLatest ||
        ModalRoute.of(context)?.isCurrent == false ||
        !inForeground(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    unawaited(widget.hub.markRead(widget.peer).catchError((Object _) {}));
  }

  Future<void> _restoreDraft() async {
    try {
      final saved = await widget.preferences.draft(_draftKey);
      if (mounted && _draft.text.isEmpty && _editing == null) {
        _draft.text = saved;
      }
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).saveError);
    }
  }

  void _startReply(PeerMessage message) {
    if (_editing != null) _endEditing();
    setState(() => _replyTo = message);
    _composerFocus.requestFocus();
  }

  void _endEditing() {
    setState(() => _editing = null);
    _draft.text = _beforeEditing ?? '';
    _beforeEditing = null;
  }

  Future<void> _file(Future<void> Function() run) async {
    setState(() => _fileBusy = true);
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
      if (mounted) setState(() => _fileBusy = false);
    }
  }

  Future<void> _attach({String mimeType = '*/*'}) async {
    final oneTime = _oneTime;
    final sources = await chooseFiles(mimeType: mimeType);
    try {
      if (sources.length == 1) {
        final source = sources.single;
        if (isVideoName(source.name)) {
          final size = await File(source.path).length();
          if (!mounted) return;
          final choice = await editVideo(
            context,
            engine: widget.hub.engine,
            path: source.path,
            name: source.name,
            size: size,
            oneTime: oneTime,
          );
          if (choice == null) return;
          final (:caption, :draft, oneTime: videoOnce) = choice;
          _keepOneTime(videoOnce);
          await (draft == null
              ? widget.hub.sendFile(
                  widget.peer,
                  source.path,
                  source.name,
                  caption: caption,
                  oneTime: videoOnce,
                )
              : widget.hub.sendDraft(
                  widget.peer,
                  draft,
                  '${path.basenameWithoutExtension(source.name)}.mp4',
                  caption: caption,
                  oneTime: videoOnce,
                ));
          return;
        }
        if (oneTime && !_oneTimeMedia(source.name)) {
          await widget.hub.sendFile(widget.peer, source.path, source.name);
          return;
        }
        if (!_editable(source.name) ||
            !await _sendEdited(source, oneTime: oneTime)) {
          await widget.hub.sendFile(
            widget.peer,
            source.path,
            source.name,
            oneTime: oneTime && _oneTimeMedia(source.name),
          );
        }
        return;
      }
      // Pictures and videos go together, other files one by one.
      final album = [
        for (final source in sources)
          if (_editable(source.name) ||
              isVideoName(source.name) ||
              source.name.toLowerCase().endsWith('.gif'))
            source,
      ];
      final sendAlbum =
          album.length > 1 &&
          (!oneTime || album.every((source) => _oneTimeMedia(source.name)));
      if (sendAlbum) {
        if (!mounted) return;
        final draft = await Navigator.push<AlbumDraft>(
          context,
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => AlbumPage(files: album),
          ),
        );
        if (draft == null) return;
        await widget.hub.sendAlbum(widget.peer, draft, oneTime: oneTime);
      }
      for (final source in sources) {
        if (sendAlbum && album.contains(source)) continue;
        if (oneTime && !_oneTimeMedia(source.name)) {
          await widget.hub.sendFile(widget.peer, source.path, source.name);
          continue;
        }
        await widget.hub.sendFile(
          widget.peer,
          source.path,
          source.name,
          oneTime: oneTime && _oneTimeMedia(source.name),
        );
      }
    } finally {
      for (final source in sources) {
        await source.discard();
      }
    }
  }

  Future<void> _acceptAlbum(List<PeerMessage> parts) async {
    for (final part in parts) {
      if (part.file!.state == FileState.offered) {
        await widget.hub.acceptFile(widget.peer, part);
      }
    }
  }

  /// One file of an album with all it can do.
  Future<void> _openPart(PeerMessage part) => showDialog<void>(
    context: context,
    builder: (_) => ListenableBuilder(
      listenable: widget.hub,
      builder: (_, _) {
        // As it is now.
        final current = _messages.where((m) => m.sequence == part.sequence);
        if (current.isEmpty) return const SizedBox.shrink();
        final partMessage = current.first;
        final file = partMessage.file;
        final oneTime = file?.oneTime == true;
        final readyToView =
            file?.state == FileState.ready ||
            partMessage.outgoing && file?.state == FileState.waiting;
        return AlertDialog(
          content: oneTime
              ? FileMessage(
                  file: file!,
                  outgoing: partMessage.outgoing,
                  online:
                      widget.hub.thread(widget.peer)?.presence ==
                      PeerPresence.online,
                  progress: widget.hub.fileProgress(
                    widget.peer,
                    partMessage.id,
                  ),
                  onAccept: () => _file(
                    () => widget.hub.acceptFile(widget.peer, partMessage),
                  ),
                  onCancel: () => _file(
                    () => widget.hub.cancelFile(widget.peer, partMessage),
                  ),
                  onSave: () {},
                  preview: !readyToView
                      ? null
                      : () => widget.hub.previews.oneTime(
                          widget.peer,
                          file.meta,
                          outgoing: partMessage.outgoing,
                        ),
                  onOpenOneTime: !readyToView
                      ? null
                      : () {
                          Navigator.pop(context);
                          unawaited(
                            partMessage.outgoing
                                ? _openOutgoingOneTime(partMessage)
                                : _openOneTime(partMessage),
                          );
                        },
                )
              : _body(partMessage, widget.hub.thread(widget.peer)),
        );
      },
    ),
  );

  // An animation would lose its frames.
  static bool _editable(String name) => const [
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.bmp',
  ].contains(path.extension(name).toLowerCase());

  /// Edits and sends a picture; false to send the file as it is.
  static bool _oneTimeMedia(String name) =>
      isVideoName(name) ||
      const [
        '.jpg',
        '.jpeg',
        '.png',
        '.webp',
        '.bmp',
        '.gif',
      ].contains(path.extension(name).toLowerCase());

  /// Remembers the editor's view-once choice for the next media selection.
  void _keepOneTime(bool value) {
    if (mounted && value != _oneTime) setState(() => _oneTime = value);
  }

  Future<bool> _sendEdited(ChosenFile source, {bool oneTime = false}) async {
    final file = File(source.path);
    if (await file.length() > 40 * 1024 * 1024) return false;
    final data = await file.readAsBytes();
    if (!mounted) return true;
    try {
      final sent = await editPicture(
        context,
        data,
        mayKeepOriginal: true,
        action: AppLocalizations.of(context).peerSend,
        oneTime: oneTime,
        use: (edited) async {
          _keepOneTime(edited.oneTime);
          if (edited.original) {
            await widget.hub.sendFile(
              widget.peer,
              source.path,
              source.name,
              caption: edited.caption,
              oneTime: edited.oneTime,
            );
            return true;
          }
          await widget.hub.sendPicture(
            widget.peer,
            await edited.render(edited.high ? 2048 : 1280),
            '${path.basenameWithoutExtension(source.name)}.jpg',
            caption: edited.caption,
            oneTime: edited.oneTime,
          );
          return true;
        },
      );
      return sent ?? true;
    } on FormatException {
      // Not a picture after all.
      return false;
    }
  }

  Future<void> _sticker() async {
    final choice = await chooseSticker(context, widget.hub);
    if (choice == null || !mounted) return;
    await _sendSticker(choice);
  }

  Future<void> _gif() async {
    final gif = await chooseSavedGif(context, widget.hub.gifs);
    if (gif == null || !mounted) return;
    await widget.hub.sendGif(widget.peer, gif, oneTime: _oneTime);
  }

  Future<void> _sendSticker(StickerChoice choice) async {
    final id = PeerMessageStore.newId();
    _stickerEntrances.queue(id);
    if (choice.builtin case final builtin?) {
      try {
        await widget.hub.sendBuiltinSticker(widget.peer, builtin, id: id);
      } catch (_) {
        _stickerEntrances.cancel(id);
        rethrow;
      }
    } else {
      try {
        await widget.hub.sendSticker(
          widget.peer,
          choice.pack!,
          choice.sticker!,
          id: id,
        );
      } catch (_) {
        _stickerEntrances.cancel(id);
        rethrow;
      }
    }
    try {
      await widget.hub.stickers.remember(choice);
    } catch (_) {
      // Sending succeeded; failure to save it as recent must not report a send
      // error or discard the entrance animation.
    }
  }

  Future<void> _save(PeerMessage message) => saveStoredFile(
    message.file!.name,
    (target) => widget.hub.exportFile(widget.peer, message, target),
  );

  void _voiceError(Object error) {
    if (!mounted) return;
    final strings = AppLocalizations.of(context);
    _notice(
      error is MicrophoneDenied ? strings.voiceDenied : strings.mediaError,
    );
  }

  /// Plays the voice message that follows the one that was heard.
  void _playNext(String meta) {
    final at = _messages.indexWhere((m) => m.file?.meta == meta);
    if (!mounted || at < 1) return;
    final next = _messages[at - 1];
    final file = next.file;
    if (file == null ||
        next.outgoing ||
        file.state != FileState.ready ||
        !isVoice(file.name, file.size)) {
      return;
    }
    unawaited(
      widget.hub.voice
          .toggle(widget.peer, file.meta, outgoing: false)
          .catchError((Object _) {}),
    );
  }

  Future<void> _openVideo(PeerMessage message) async {
    final file = message.file!;
    final oneTime = file.oneTime;
    final incomingOneTime = oneTime && !message.outgoing;
    int? handle;
    var secureEnabled = false;
    try {
      if (oneTime) {
        await widget.hub.setOneTimeScreenSecure(true);
        secureEnabled = true;
      }
      handle = oneTime
          ? incomingOneTime
                ? await widget.hub.consumeOneTimeMedia(widget.peer, message)
                : await widget.hub.engine.openOneTimeMedia(
                    widget.peer,
                    file.meta,
                    outgoing: true,
                  )
          : await widget.hub.engine.openMedia(
              widget.peer,
              file.meta,
              outgoing: message.outgoing,
            );
      if (handle == null) return;
      if (!mounted) return;
      final opened = handle;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => VideoPage(
            title: file.name,
            open: () => MediaController.open(handle: opened, video: true),
            onSave: file.state == FileState.ready && !file.oneTime
                ? () => unawaited(_file(() => _save(message)))
                : null,
            bottom: oneTime && file.label.isNotEmpty
                ? (_, _) => OneTimeCaption(file.label)
                : null,
          ),
        ),
      );
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).mediaError);
    } finally {
      if (handle != null) await widget.hub.engine.closeMedia(handle);
      if (incomingOneTime && handle != null) {
        await widget.hub.finishOneTimeMedia(widget.peer, message);
      }
      if (secureEnabled) {
        await widget.hub
            .setOneTimeScreenSecure(false)
            .catchError((Object _) {});
      }
    }
  }

  Future<void> _openOneTime(PeerMessage message) async {
    final file = message.file!;
    if (isVideoName(file.name)) {
      await _openVideo(message);
      return;
    }
    final strings = AppLocalizations.of(context);
    int? handle;
    var secureEnabled = false;
    try {
      await widget.hub.setOneTimeScreenSecure(true);
      secureEnabled = true;
      handle = await widget.hub.consumeOneTimeMedia(widget.peer, message);
      if (handle == null) return;
      try {
        final bytes = await widget.hub.readOneTimePicture(widget.peer, message);
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (_) => OneTimePicture(bytes: bytes, caption: file.label),
        );
      } finally {
        await widget.hub.engine.closeMedia(handle);
      }
    } catch (_) {
      if (mounted) _notice(strings.mediaError);
    } finally {
      if (handle != null) {
        await widget.hub.finishOneTimeMedia(widget.peer, message);
      }
      if (secureEnabled) {
        await widget.hub
            .setOneTimeScreenSecure(false)
            .catchError((Object _) {});
      }
    }
  }

  Future<void> _openOutgoingOneTime(PeerMessage message) async {
    final file = message.file!;
    if (isVideoName(file.name)) {
      await _openVideo(message);
      return;
    }
    var secureEnabled = false;
    try {
      await widget.hub.setOneTimeScreenSecure(true);
      secureEnabled = true;
      final bytes = await widget.hub.engine.readOneTimeFile(
        widget.peer,
        file.meta,
        outgoing: true,
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => OneTimePicture(bytes: bytes, caption: file.label),
      );
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).mediaError);
    } finally {
      if (secureEnabled) {
        await widget.hub
            .setOneTimeScreenSecure(false)
            .catchError((Object _) {});
      }
    }
  }

  Future<void> _openOneTimeText(PeerMessage message) async {
    if (!_openingOneTimeTexts.add(message.id)) return;
    try {
      final deadline = await widget.hub.openOneTimeText(
        widget.peer,
        message.id,
      );
      if (!mounted || deadline == null) return;
      setState(
        () => _textCountdowns[message.id] =
            (deadline.difference(DateTime.now()).inMilliseconds / 1000).ceil(),
      );
      _startOneTimeTextCountdown(message, deadline);
    } finally {
      _openingOneTimeTexts.remove(message.id);
    }
  }

  /// A player for a sound or a video that is complete on this device.
  Widget? _media(PeerMessage message) {
    final file = message.file!;
    if (file.oneTime && file.state == FileState.viewed && !message.outgoing) {
      return null;
    }
    if (file.oneTime) {
      return null;
    }
    final complete =
        file.state == FileState.ready ||
        message.outgoing && file.state == FileState.waiting;
    if (!complete) return null;
    if (isAudioName(file.name)) {
      return VoiceMessage(
        key: ValueKey(file.meta),
        playback: widget.hub.voice,
        peer: widget.peer,
        meta: file.meta,
        outgoing: message.outgoing,
        name: isVoice(file.name, file.size) ? null : file.name,
        onFailed: () => _notice(AppLocalizations.of(context).mediaError),
      );
    }
    if (isVideoName(file.name)) {
      return VideoTile(
        key: ValueKey(file.meta),
        unasked: decodesUnasked(outgoing: message.outgoing),
        poster: () => widget.hub.posters.of(
          widget.peer,
          file.meta,
          outgoing: message.outgoing,
        ),
        onOpen: () => _openVideo(message),
      );
    }
    return null;
  }

  Future<void> _install(PeerMessage message) async {
    final strings = AppLocalizations.of(context);
    try {
      final title = await widget.hub.stickers.installReceived(
        widget.peer,
        message,
      );
      _notice('${strings.stickerPackAdded}: $title');
    } catch (_) {
      _notice(strings.stickerError);
    }
  }

  Widget _fileTile(PeerAttachment file, {required bool outgoing}) {
    final files = widget.hub.files(widget.peer);
    return PeerAttachmentTile(
      file: file,
      outgoing: outgoing,
      online: widget.hub.thread(widget.peer)?.presence == PeerPresence.online,
      busy: _fileBusy,
      onAccept: () => _file(() => files.accept(file.id)),
      onCancel: () => _file(() => files.cancel(file.id)),
      onSave: () => _file(() => files.save(file)),
      onDiscard: () => _file(() => files.discard(file.id)),
    );
  }

  Future<void> _actions(PeerMessage message) async {
    final choice = await showMessageActions(
      context,
      message,
      mayForward:
          widget.hub.mayForward(widget.peer) && message.file?.oneTime != true,
    );
    if (choice == null || !mounted) return;
    if ((message.oneTime || message.file?.oneTime == true) &&
        choice.action != MessageAction.select &&
        choice.action != MessageAction.delete &&
        choice.action != MessageAction.deleteForAll) {
      return;
    }
    try {
      if (choice.emoji case final emoji?) {
        if (message.oneTime || message.file?.oneTime == true) return;
        Haptics.select();
        await widget.hub.react(widget.peer, message, emoji);
        return;
      }
      switch (choice.action!) {
        case MessageAction.reply:
          _startReply(message);
        case MessageAction.save:
          if (message.file?.oneTime != true) {
            await _file(() => _save(message));
          }
        case MessageAction.saveGif:
          if (message.file?.oneTime != true) {
            await saveGif(
              context,
              widget.hub.gifs,
              () => widget.hub.engine.readFile(
                widget.peer,
                message.file!.meta,
                outgoing: message.outgoing,
              ),
            );
          }
        case MessageAction.copy:
          if (message.oneTime || message.file?.oneTime == true) return;
          await Clipboard.setData(ClipboardData(text: message.text));
          Haptics.select();
        case MessageAction.forward:
          final to = await chooseRecipient(
            context,
            widget.hub,
            file: message.file != null,
          );
          if (to == null) return;
          await _file(() => widget.hub.forward(widget.peer, message, to));
        case MessageAction.pin:
          if (message.oneTime || message.file?.oneTime == true) return;
          await widget.hub.pin(widget.peer, message);
          Haptics.select();
        case MessageAction.edit:
          if (message.oneTime || message.file?.oneTime == true) return;
          if (_editing == null) _beforeEditing = _draft.text;
          setState(() {
            _replyTo = null;
            _editing = message;
          });
          _draft.text = message.text;
          _composerFocus.requestFocus();
        case MessageAction.select:
          _toggleSelected(message);
        case MessageAction.delete:
          await widget.hub.deleteMessage(widget.peer, message);
          Haptics.press();
        case MessageAction.deleteForAll:
          await widget.hub.deleteMessage(widget.peer, message, forPeer: true);
          Haptics.press();
      }
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).peerHistoryError);
    }
  }

  /// Selects a message, with its album, or takes it out again.
  void _toggleSelected(PeerMessage message) {
    Haptics.select();
    final album = message.file?.album?.id;
    final sequences = [
      for (final other in _messages)
        if (other.sequence == message.sequence ||
            album != null &&
                other.outgoing == message.outgoing &&
                other.file?.album?.id == album)
          other.sequence,
    ];
    setState(
      () => _selected.contains(message.sequence)
          ? _selected.removeAll(sequences)
          : _selected.addAll(sequences),
    );
    widget.back?.cancel = _selected.isEmpty ? null : _endSelection;
  }

  void _endSelection() {
    widget.back?.cancel = null;
    if (mounted) setState(_selected.clear);
  }

  /// What is selected, the oldest first.
  List<PeerMessage> get _selection => [
    for (final message in _messages.reversed)
      if (_selected.contains(message.sequence)) message,
  ];

  SelectionBar _selectionBar(List<PeerMessage> selection) {
    bool once(PeerMessage m) => m.oneTime || m.file?.oneTime == true;
    final texts = [
      for (final message in selection)
        if (!once(message) &&
            message.text.isNotEmpty &&
            (message.file == null || message.file!.label.isNotEmpty))
          message.text,
    ];
    final forwards =
        widget.hub.mayForward(widget.peer) &&
        selection.every(
          (m) =>
              !once(m) && (m.file == null || m.file!.state == FileState.ready),
        );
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
      onForward: forwards ? () => _forwardSelected(selection) : null,
      onDelete: () => _deleteSelected(selection),
    );
  }

  Future<void> _forwardSelected(List<PeerMessage> selection) async {
    final to = await chooseRecipient(
      context,
      widget.hub,
      file: selection.any((message) => message.file != null),
    );
    if (to == null || !mounted) return;
    _endSelection();
    // One by one: they arrive in this order.
    await _file(() async {
      for (final message in selection) {
        await widget.hub.forward(widget.peer, message, to);
      }
    });
  }

  Future<void> _deleteSelected(List<PeerMessage> selection) async {
    final strings = AppLocalizations.of(context);
    final forAll = await askDeleteSelected(
      context,
      selection.length,
      here: true,
      everywhere: selection.every((message) => message.outgoing),
    );
    if (forAll == null || !mounted) return;
    _endSelection();
    try {
      for (final message in selection) {
        await widget.hub.deleteMessage(widget.peer, message, forPeer: forAll);
      }
      Haptics.press();
    } catch (_) {
      _notice(strings.peerHistoryError);
    }
  }

  String? _status(PeerMessage message, AppLocalizations strings) => [
    if (message.edited) strings.messageEdited,
    if (message.oneTime && message.outgoing) strings.attachmentViewOnce,
    if (message.outgoing)
      message.read
          ? strings.messageRead
          : message.delivered
          ? strings.messageDelivered
          : strings.messageQueued,
  ].join(' · ').nonEmpty;

  @override
  void dispose() {
    widget.back?.cancel = null;
    widget.hub.voice.onHeard = null;
    unawaited(widget.hub.voice.stop());
    unawaited(_voice.close());
    _typingIdle?.cancel();
    for (final timer in _textExpiryTimers.values) {
      timer.cancel();
    }
    if (_typing) unawaited(widget.hub.setTyping(widget.peer, false));
    unawaited(_changes?.cancel());
    unawaited(_fileErrors?.cancel());
    _lifecycle.dispose();
    _draft.dispose();
    _composerFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onDraft() {
    final active = _draft.text.trim().isNotEmpty;
    _typingIdle?.cancel();
    if (active) {
      _typingIdle = Timer(const Duration(seconds: 4), () => _setTyping(false));
    }
    _setTyping(active);
  }

  void _setTyping(bool typing) {
    // The engine refreshes a continuing state and drops duplicates.
    if (!typing && !_typing) return;
    _typing = typing;
    unawaited(widget.hub.setTyping(widget.peer, typing));
  }

  /// Reloads every message shown so far: any of them may have been edited,
  /// deleted or reacted to.
  Future<void> _reload({bool reset = false}) async {
    final run = ++_reloads;
    try {
      final shown = reset ? 0 : _messages.length;
      final anchor = _historyAnchor;
      var page = await widget.hub.page(
        widget.peer,
        before: anchor == null ? null : anchor + 1,
      );
      final messages = [...page.messages];
      while (page.hasMore && messages.length < shown) {
        page = await widget.hub.page(
          widget.peer,
          before: messages.last.sequence,
        );
        messages.addAll(page.messages);
      }
      final pinned = await widget.hub.pinned(widget.peer);
      // A newer reload shows a newer state.
      if (!mounted || run != _reloads) return;
      if (anchor == null || reset) {
        final previous = {for (final message in _messages) message.id: message};
        for (final message in messages) {
          final old = previous[message.id];
          final wasSticker = old != null && _isSticker(old);
          final boundary = _latestSequenceBoundary;
          final newerThanBoundary =
              boundary != null && message.sequence > boundary;
          final recent =
              DateTime.now().difference(message.time).abs() <=
              const Duration(seconds: 5);
          if (!wasSticker &&
              _isSticker(message) &&
              (old != null || recent || newerThanBoundary)) {
            _stickerEntrances.queue(message.id);
          }
        }
      }
      setState(() {
        _messages
          ..clear()
          ..addAll(messages);
        _hasMore = page.hasMore;
        _pinned = pinned;
        _failed = false;
        _selected.retainAll({for (final m in messages) m.sequence});
      });
      if (_selected.isEmpty) widget.back?.cancel = null;
      _syncOneTimeTextTimers(messages);
      _openRequestedPackPreview(messages);
      _markRead();
    } catch (_) {
      if (mounted && run == _reloads) setState(() => _failed = true);
    }
  }

  void _openRequestedPackPreview(List<PeerMessage> messages) {
    if (!mounted || _covered || _showingPackPreview) return;
    final message = messages.reversed
        .where(
          (message) => widget.hub.takeStickerPackRequest(widget.peer, message),
        )
        .firstOrNull;
    if (message == null) return;
    _showingPackPreview = true;
    unawaited(() async {
      try {
        await showStickerPackPreview(
          context: context,
          load: () => widget.hub.stickers.previewReceived(widget.peer, message),
          add: widget.hub.stickers.installPreview,
          discard: widget.hub.stickers.discardPreview,
          isInstalled: (id) => widget.hub.stickers.packById(id) != null,
          picture: widget.hub.stickers.picture,
        );
      } finally {
        if (mounted) {
          _showingPackPreview = false;
          _openRequestedPackPreview(_messages);
        }
      }
    }());
  }

  void _syncOneTimeTextTimers(List<PeerMessage> messages) {
    final active = {
      for (final message in messages)
        if (message.oneTime && !message.outgoing && message.text.isNotEmpty)
          message.id,
    };
    for (final id in _textExpiryTimers.keys.toList()) {
      if (!active.contains(id)) {
        _textExpiryTimers.remove(id)?.cancel();
        _textCountdowns.remove(id);
      }
    }
    for (final message in messages) {
      if (!active.contains(message.id) ||
          _textCountdowns.containsKey(message.id) ||
          !_restoringOneTimeTexts.add(message.id)) {
        continue;
      }
      unawaited(
        _restoreOneTimeText(message).whenComplete(() {
          _restoringOneTimeTexts.remove(message.id);
        }),
      );
    }
  }

  Future<void> _restoreOneTimeText(PeerMessage message) async {
    final deadline = await widget.hub.oneTimeTextDeadline(
      widget.peer,
      message.id,
    );
    if (!mounted ||
        deadline == null ||
        !_messages.any((m) => m.id == message.id)) {
      return;
    }
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      await widget.hub.expireOneTimeText(widget.peer, message.id, deadline);
      return;
    }
    setState(
      () => _textCountdowns[message.id] = (remaining.inMilliseconds / 1000)
          .ceil(),
    );
    _startOneTimeTextCountdown(message, deadline);
  }

  void _startOneTimeTextCountdown(PeerMessage message, DateTime deadline) {
    _textExpiryTimers.remove(message.id)?.cancel();
    _textExpiryTimers[message.id] = Timer.periodic(
      const Duration(milliseconds: 200),
      (timer) {
        final remaining = deadline.difference(DateTime.now());
        if (!mounted || remaining <= Duration.zero) {
          timer.cancel();
          _textExpiryTimers.remove(message.id);
          if (mounted) setState(() => _textCountdowns.remove(message.id));
          unawaited(_reload());
          return;
        }
        final seconds = (remaining.inMilliseconds / 1000).ceil();
        if (_textCountdowns[message.id] != seconds) {
          setState(() => _textCountdowns[message.id] = seconds);
        }
      },
    );
  }

  Future<void> _older() async {
    if (_loading || _messages.isEmpty) return;
    final anchor = _historyAnchor;
    final cursor = _messages.last.sequence;
    setState(() => _loading = true);
    try {
      final page = await widget.hub.page(widget.peer, before: cursor);
      if (!mounted || anchor != _historyAnchor) return;
      setState(() {
        if (_messages.isEmpty || cursor == _messages.last.sequence) {
          _messages.addAll(page.messages);
          _hasMore = page.hasMore;
        }
      });
    } catch (_) {
      if (mounted && anchor == _historyAnchor) {
        setState(() => _failed = true);
      }
    } finally {
      if (mounted && anchor == _historyAnchor) {
        setState(() => _loading = false);
      }
    }
  }

  void _onScroll() {
    final away = _scroll.offset > 96;
    if (away == _awayFromLatest) return;
    if (away) _rememberLatestBoundary();
    setState(() => _awayFromLatest = away);
    if (!away) {
      if (_historyAnchor == null) _latestSequenceBoundary = null;
      _markRead();
    }
  }

  void _rememberLatestBoundary() {
    if (_latestSequenceBoundary != null || _messages.isEmpty) return;
    _latestSequenceBoundary = _messages.fold<int>(
      0,
      (newest, message) =>
          message.sequence > newest ? message.sequence : newest,
    );
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _latest() async {
    ++_navigation;
    if (_historyAnchor != null) {
      setState(() {
        _historyAnchor = null;
        _loading = false;
      });
      await _reload(reset: true);
    }
    if (!mounted) return;
    _latestSequenceBoundary = null;
    _scrollToEnd();
    if (!_awayFromLatest) _markRead();
  }

  Future<void> _jumpTo(PeerMessage target) async {
    final navigation = ++_navigation;
    final strings = AppLocalizations.of(context);
    try {
      final page = await widget.hub.page(
        widget.peer,
        before: target.sequence + 1,
      );
      if (!mounted || navigation != _navigation) return;
      if (page.messages.firstOrNull?.sequence != target.sequence) {
        _notice(strings.messageUnavailable);
        return;
      }
      _rememberLatestBoundary();
      ++_reloads;
      setState(() {
        _historyAnchor = target.sequence;
        _messages
          ..clear()
          ..addAll(page.messages);
        _hasMore = page.hasMore;
        _loading = _failed = false;
        _selected.clear();
      });
      widget.back?.cancel = null;
      _scrollToEnd();
    } catch (_) {
      if (mounted && navigation == _navigation) {
        _notice(strings.peerHistoryError);
      }
    }
  }

  Future<void> _toggleReaction(PeerMessage message, String emoji) async {
    try {
      await widget.hub.react(widget.peer, message, emoji);
    } catch (_) {
      if (mounted) _notice(AppLocalizations.of(context).peerHistoryError);
    }
  }

  /// Shows the message that [reply] answers, as the Kotlin client does.
  Future<void> _openQuote(PeerMessage reply) async {
    Haptics.select();
    final strings = AppLocalizations.of(context);
    final original = await widget.hub.quoted(widget.peer, reply);
    if (!mounted) return;
    if (original == null) {
      _notice(strings.messageUnavailable);
      return;
    }
    await _jumpTo(original);
  }

  Future<void> _searchHistory() async {
    final selected = await showMessageSearch(
      context,
      hub: widget.hub,
      peer: widget.peer,
    );
    if (mounted && selected != null) await _jumpTo(selected);
  }

  Future<void> _openContactDetails() async {
    final selected = await showContactDetails(
      context,
      hub: widget.hub,
      peer: widget.peer,
      notifications: widget.notifications,
    );
    if (mounted && selected != null) await _jumpTo(selected);
  }

  Future<void> _send({bool oneTime = false}) async {
    final strings = AppLocalizations.of(context);
    final submitted = _draft.text;
    final text = submitted.trim();
    if (text.isEmpty || _sending) return;
    _sending = true;
    try {
      final editing = _editing;
      if (editing != null) {
        await widget.hub.edit(widget.peer, editing.id, text);
      } else {
        final reply = _replyTo;
        await widget.hub.send(
          widget.peer,
          text,
          oneTime: oneTime,
          reply: reply == null || oneTime
              ? null
              : (id: reply.id, text: messagePreview(strings, reply)),
        );
        widget.preferences.clearDraftIf(_draftKey, submitted);
        Haptics.done();
      }
      if (!mounted) return;
      if (editing != null) {
        if (_editing == editing) _endEditing();
      } else {
        setState(() => _replyTo = null);
        if (_draft.text == submitted) _draft.clear();
        await _latest();
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).peerSendError)),
      );
    } finally {
      _sending = false;
    }
  }

  static bool _isSticker(PeerMessage message) => switch (message.file) {
    final file? =>
      isSticker(file.name, file.size) &&
          (message.outgoing || file.state == FileState.ready),
    null => false,
  };

  Widget? _body(PeerMessage message, HubThread? thread) {
    final file = message.file;
    if (file == null) return null;
    final media = _media(message);
    final showPicture = MessengerHub.isPicture(file) && !file.oneTime;
    final body = FileMessage(
      file: file,
      media: media,
      compact: media != null && isAudioName(file.name),
      picture: showPicture
          ? () => widget.hub.picture(widget.peer, message)
          : null,
      preview: message.outgoing && !file.oneTime
          ? null
          : () async {
              if (file.oneTime) {
                if (file.state != FileState.ready &&
                    !(message.outgoing && file.state == FileState.waiting)) {
                  return null;
                }
                return widget.hub.previews.oneTime(
                  widget.peer,
                  file.meta,
                  outgoing: message.outgoing,
                );
              }
              return widget.hub.previews.of(
                widget.peer,
                file.meta,
                outgoing: false,
              );
            },
      outgoing: message.outgoing,
      online: thread?.presence == PeerPresence.online,
      progress: widget.hub.fileProgress(widget.peer, message.id),
      onInstall:
          isStickerPack(file.name) &&
              widget.hub.stickers.packById(stickerPackFileId(file.name)!) ==
                  null
          ? () => _install(message)
          : null,
      onOpenOneTime: file.oneTime
          ? () => message.outgoing
                ? _openOutgoingOneTime(message)
                : _openOneTime(message)
          : null,
      onAccept: () => _file(() => widget.hub.acceptFile(widget.peer, message)),
      onCancel: () => _file(() => widget.hub.cancelFile(widget.peer, message)),
      onSave: () => _file(() => _save(message)),
    );
    if (!_isSticker(message)) return body;
    return StickerMessage(
      key: ValueKey(file.meta),
      hub: widget.hub,
      peer: widget.peer,
      message: message,
      file: body,
      playEntrance: _shouldPlayStickerEntrance(message),
      onEntrancePlayed: () => _markStickerEntrancePlayed(message.id),
    );
  }

  bool _shouldPlayStickerEntrance(PeerMessage message) {
    return _stickerEntrances.shouldPlay(message.id);
  }

  void _markStickerEntrancePlayed(String id) {
    if (!mounted || !_stickerEntrances.shouldPlay(id)) return;
    setState(() => _stickerEntrances.markPlayed(id));
  }

  Widget _historyItem(BuildContext context, int index, HubThread? thread) {
    final message = _messages[index];
    final entry = _historyEntry(context, index, thread);
    if (_selected.isEmpty ||
        message.notice ||
        (albumAt(_messages, index)?.isEmpty ?? false)) {
      return entry;
    }
    return SelectableMessage(
      key: ValueKey('select-${message.sequence}'),
      selected: _selected.contains(message.sequence),
      onToggle: () => _toggleSelected(message),
      child: entry,
    );
  }

  Widget _historyEntry(BuildContext context, int index, HubThread? thread) {
    final strings = AppLocalizations.of(context);
    final message = _messages[index];
    if (message.notice) {
      return _Notice(
        key: ValueKey(message.sequence),
        text: messagePreview(strings, message),
        onTap: message.text == noticeVerifyRequest && !message.outgoing
            ? () => showFingerprint(
                context,
                widget.hub,
                widget.peer,
                answering: true,
              )
            : null,
        onRemove: () => unawaited(
          widget.hub
              .deleteMessage(widget.peer, message)
              .catchError((Object _) {}),
        ),
      );
    }
    final album = albumAt(_messages, index);
    if (album case final parts?
        when parts.isNotEmpty &&
            parts.any(
              (part) =>
                  part.file?.oneTime == true &&
                  part.file!.state == FileState.viewed,
            )) {
      return _albumBubble(message, parts, thread, strings);
    }
    if (album == null &&
        message.file?.oneTime == true &&
        message.file!.state == FileState.viewed) {
      return MessageBubble(
        key: ValueKey(message.sequence),
        text: strings.messageDeleted,
        outgoing: message.outgoing,
        time: message.time,
      );
    }
    if (album != null && album.isEmpty) return const SizedBox.shrink();
    if (message.oneTime && message.text.isEmpty) {
      return MessageBubble(
        key: ValueKey(message.sequence),
        text: message.outgoing && message.read
            ? strings.messageDeleted
            : strings.messageExpired,
        outgoing: message.outgoing,
        time: message.time,
      );
    }
    return SwipeReply(
      key: ValueKey(message.sequence),
      highlighted: message.sequence == _historyAnchor,
      outgoing: message.outgoing,
      onReply: () {
        if (!message.oneTime) _startReply(album?.firstOrNull ?? message);
      },
      child: album != null && album.length > 1
          ? _albumBubble(message, album, thread, strings)
          : MessageBubble(
              text: message.oneTime && !message.outgoing ? '' : message.text,
              quote: message.oneTime ? null : message.reply?.text,
              onQuote: message.oneTime || message.reply == null
                  ? null
                  : () => _openQuote(message),
              chips: message.oneTime
                  ? const []
                  : reactionChips(message.reactions),
              onReaction: (emoji) => unawaited(_toggleReaction(message, emoji)),
              onActions: message.oneTime ? null : () => _actions(message),
              body:
                  message.oneTime &&
                      !message.outgoing &&
                      message.text.isNotEmpty
                  ? _OneTimeText(
                      text: message.text,
                      seconds: _textCountdowns[message.id],
                      onOpen: () => unawaited(_openOneTimeText(message)),
                    )
                  : _body(message, thread),
              below: message.oneTime || (thread?.blocked ?? true)
                  ? null
                  : LinkCard.of(
                      widget.hub,
                      message.text,
                      torOnly:
                          widget.hub.contactOnly(widget.peer) == PeerRoute.tor,
                    ),
              plain: _isSticker(message),
              outgoing: message.outgoing,
              time: message.time,
              status: _status(message, strings),
            ),
    );
  }

  Widget _albumBubble(
    PeerMessage message,
    List<PeerMessage> album,
    HubThread? thread,
    AppLocalizations strings,
  ) {
    if (album.every(
      (part) =>
          part.file?.oneTime == true && part.file!.state == FileState.viewed,
    )) {
      return MessageBubble(
        text: strings.messageDeleted,
        outgoing: message.outgoing,
        time: message.time,
      );
    }
    return MessageBubble(
      text: '',
      outgoing: message.outgoing,
      time: message.time,
      quote: album.any((part) => part.file?.oneTime == true)
          ? null
          : message.reply?.text,
      status: _status(
        album.firstWhere(
          (part) => !part.delivered,
          orElse: () =>
              album.firstWhere((part) => !part.read, orElse: () => message),
        ),
        strings,
      ),
      reactions: album.any((part) => part.file?.oneTime == true)
          ? const []
          : {
              for (final part in album)
                for (final reaction in part.reactions) reaction.emoji,
            }.toList(),
      onActions: album.any((part) => part.file?.oneTime == true)
          ? null
          : () => _actions(album.first),
      body: AlbumMessage(
        hub: widget.hub,
        peer: widget.peer,
        parts: album,
        online: thread?.presence == PeerPresence.online,
        onAccept: () => _file(() => _acceptAlbum(album)),
        onOpen: _openPart,
        onActions: _actions,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: widget.hub,
      builder: (context, _) {
        final thread = widget.hub.thread(widget.peer);
        final files = widget.hub.files(widget.peer);
        final title = thread?.title ?? '${widget.peer.substring(0, 12)}…';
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
                  title: ContactChatTitle(
                    title: title,
                    thread: thread,
                    missing: widget.hub.missingRoute(widget.peer),
                    route: widget.hub.engine.peer(widget.peer)?.route,
                    onTap: _openContactDetails,
                  ),
                  actions: [
                    IconButton(
                      key: const ValueKey('contact-search'),
                      tooltip: strings.messageSearch,
                      onPressed: _searchHistory,
                      icon: const Icon(Icons.search_rounded),
                    ),
                    ContactMenu(
                      hub: widget.hub,
                      peer: widget.peer,
                      notifications: widget.notifications,
                    ),
                  ],
                ),
          body: ChatWallpaperView(
            wallpapers: widget.hub.wallpapers,
            peer: widget.peer,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: conversationWidth),
                child: Column(
                  children: [
                    if (_pinned case final pinned?)
                      PinnedMessageBanner(
                        key: const ValueKey('contact-pinned'),
                        preview: messagePreview(strings, pinned),
                        onTap: () => _jumpTo(pinned),
                        onUnpin: () => unawaited(
                          widget.hub
                              .pin(widget.peer, null)
                              .catchError((Object _) {}),
                        ),
                      ),
                    if (_failed)
                      TextButton(
                        onPressed: () => _reload(),
                        child: Text(strings.peerHistoryError),
                      ),
                    Expanded(
                      child: ContactHistory(
                        controller: _scroll,
                        itemCount: _messages.length,
                        itemBuilder: (context, index) =>
                            _historyItem(context, index, thread),
                        hasMore: _hasMore,
                        onOlder: _loading ? null : _older,
                        onLatest: _historyAnchor != null || _awayFromLatest
                            ? _latest
                            : null,
                        unread: thread?.unread ?? 0,
                      ),
                    ),
                    // Readable over a wallpaper.
                    Material(
                      color: Theme.of(context).colorScheme.surface,
                      child: SafeArea(
                        top: false,
                        child: Column(
                          children: [
                            if (files.incoming case final file?)
                              _fileTile(file, outgoing: false),
                            if (files.outgoing case final file?)
                              _fileTile(file, outgoing: true),
                            const Divider(height: 1),
                            if (thread?.blocked ?? false)
                              BlockedBar(hub: widget.hub, peer: widget.peer)
                            else ...[
                              if (_editing == null)
                                StickerSuggestions(
                                  packs: widget.hub.stickers,
                                  draft: _draft,
                                  onChosen: (choice, {required whole}) =>
                                      _file(() async {
                                        final submitted = _draft.text;
                                        await _sendSticker(choice);
                                        // A longer text was not meant as the sticker.
                                        if (whole) {
                                          widget.preferences.clearDraftIf(
                                            _draftKey,
                                            submitted,
                                          );
                                          if (mounted &&
                                              _draft.text == submitted) {
                                            _draft.clear();
                                          }
                                        }
                                      }),
                                ),
                              if (_editing ?? _replyTo case final target?)
                                ListTile(
                                  key: const ValueKey('contact-target'),
                                  dense: true,
                                  leading: Icon(
                                    _editing != null
                                        ? Icons.edit_rounded
                                        : Icons.reply_rounded,
                                  ),
                                  title: Text(
                                    messagePreview(strings, target),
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
                                focus: _composerFocus,
                                voice: _voice,
                                editing: _editing != null,
                                busy: _fileBusy,
                                onChanged: (text) {
                                  if (_editing == null) {
                                    widget.preferences.updateDraft(
                                      _draftKey,
                                      text,
                                    );
                                  }
                                },
                                onSend: _send,
                                onVoiceError: _voiceError,
                                onVoiceShort: () => _notice(strings.voiceShort),
                                onSticker: _fileBusy
                                    ? null
                                    : () => _file(_sticker),
                                onAttach: _fileBusy
                                    ? null
                                    : () => _file(_attach),
                                onGallery: _fileBusy
                                    ? null
                                    : () => _file(
                                        () => _attach(mimeType: 'image/*'),
                                      ),
                                onVideo: _fileBusy
                                    ? null
                                    : () => _file(
                                        () => _attach(mimeType: 'video/*'),
                                      ),
                                onFile: _fileBusy ? null : () => _file(_attach),
                                onGif: _fileBusy ? null : () => _file(_gif),
                                onSendOneTime: _editing == null
                                    ? () => _send(oneTime: true)
                                    : null,
                              ),
                            ],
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
    );
  }
}

class _OneTimeText extends StatelessWidget {
  const _OneTimeText({
    required this.text,
    required this.seconds,
    required this.onOpen,
  });

  final String text;
  final int? seconds;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return AnimatedSwitcher(
      duration: duration,
      child: seconds == null
          ? TextButton.icon(
              key: const ValueKey('text-locked'),
              onPressed: onOpen,
              icon: const Icon(Icons.timer_outlined),
              label: Text(strings.attachmentViewOnce),
            )
          : Padding(
              key: const ValueKey('text-open'),
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(text),
                  const SizedBox(height: 6),
                  Text(
                    strings.attachmentViewOnce,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(
                          value: seconds! / 10,
                          strokeWidth: 2,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('${seconds}s'),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}

/// Something that happened, between the messages.
class _Notice extends StatelessWidget {
  const _Notice({
    super.key,
    required this.text,
    required this.onRemove,
    this.onTap,
  });

  final String text;
  final VoidCallback onRemove;
  final VoidCallback? onTap;

  Future<void> _ask(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.messageDelete),
          ),
        ],
      ),
    );
    if (sure == true) onRemove();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: GestureDetector(
        onTap: onTap,
        onLongPress: () => _ask(context),
        onSecondaryTap: () => _ask(context),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: onTap == null ? null : theme.colorScheme.primary,
            ),
          ),
        ),
      ),
    );
  }
}

extension on String {
  String? get nonEmpty => isEmpty ? null : this;
}
