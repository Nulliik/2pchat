import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../media/media_controller.dart';
import '../media/voice.dart' show recognizesSpeech;
import 'chat_files.dart';
import 'file_message.dart';
import 'messenger_hub.dart';

/// What the profile takes on this device.
typedef ProfileUsage = ({int messages, int files, int other});

/// Measures the profile in [folder]: the message stores, the sealed files of
/// the engine and of groups, and everything else.
Future<ProfileUsage> measureProfile(Directory folder) async {
  var messages = 0, files = 0, other = 0;
  if (!await folder.exists()) return (messages: 0, files: 0, other: 0);
  await for (final entry in folder.list(recursive: true, followLinks: false)) {
    if (entry is! File) continue;
    final int size;
    try {
      size = await entry.length();
    } on FileSystemException {
      continue;
    }
    final relative = path.split(path.relative(entry.path, from: folder.path));
    final top = relative.first;
    if (top.contains('.sqlite3')) {
      messages += size;
    } else if (relative.length > 1 &&
        const {'files', 'groups', 'sticker-packs'}.contains(top)) {
      files += size;
    } else {
      other += size;
    }
  }
  return (messages: messages, files: files, other: other);
}

/// Shows what the profile takes, and frees space by removing files of chats
/// from this device; their messages stay.
class StoragePage extends StatefulWidget {
  const StoragePage({super.key, required this.hub});

  final MessengerHub hub;

  static Future<void> open(BuildContext context, MessengerHub hub) =>
      Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => StoragePage(hub: hub)),
      );

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  ProfileUsage? _usage;
  Map<ChatFileKind, ChatFileCount>? _files;
  List<Map<Object?, Object?>> _packs = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _measure();
    if (recognizesSpeech) _loadPacks();
  }

  Future<void> _selectLimit() async {
    final strings = AppLocalizations.of(context);
    final hub = widget.hub;
    final limit = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(strings.autoReceive),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              strings.autoReceiveHint,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          for (final value in MessengerHub.autoReceiveOptions)
            ListTile(
              key: ValueKey('auto-receive-$value'),
              selected: value == hub.autoReceiveMiB,
              trailing: value == hub.autoReceiveMiB
                  ? const Icon(Icons.check)
                  : null,
              title: Text(value == 0 ? strings.autoReceiveOff : '< $value MiB'),
              onTap: () => Navigator.pop(context, value),
            ),
        ],
      ),
    );
    if (!mounted || limit == null || limit == hub.autoReceiveMiB) return;
    setState(() => _busy = true);
    try {
      await hub.setAutoReceiveMiB(limit);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.autoReceiveError)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadPacks() async {
    try {
      final packs = await mediaChannel
          .invokeListMethod<Map<Object?, Object?>>('speechPacks');
      if (mounted) setState(() => _packs = packs ?? const []);
    } on PlatformException {
      // The rest of the page works without them.
    }
  }

  Future<void> _removePack(Map<Object?, Object?> pack) async {
    final strings = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.storageRemoveTitle(pack['languages'] as String)),
        content: Text(strings.voicePackRemoveText),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('speech-remove-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.storageRemove),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await mediaChannel.invokeMethod<void>('speechDelete', {
        'name': pack['name'],
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text(strings.storageFreed(fileSizeText(pack['bytes'] as int))),
        ),
      );
    } on PlatformException {
      messenger.showSnackBar(
        SnackBar(content: Text(strings.storageRemoveError)),
      );
    }
    await _loadPacks();
  }

  Future<void> _measure() async {
    final usage = await measureProfile(await widget.hub.profile.directory());
    final files = await widget.hub.chatFiles();
    if (!mounted) return;
    setState(() {
      _usage = usage;
      _files = files;
    });
  }

  Future<void> _remove(ChatFileKind kind, String title) async {
    final strings = AppLocalizations.of(context);
    final count = _files?[kind];
    if (count == null || count.count == 0) return;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.storageRemoveTitle(title)),
        content: Text(
          strings.storageRemoveText(count.count, fileSizeText(count.bytes)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('storage-remove-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.storageRemove),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final freed = await widget.hub.removeChatFiles(kind);
      Haptics.done();
      messenger.showSnackBar(
        SnackBar(content: Text(strings.storageFreed(fileSizeText(freed)))),
      );
    } catch (_) {
      messenger.showSnackBar(
        SnackBar(content: Text(strings.storageRemoveError)),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
      await _measure();
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final compact =
        MediaQuery.sizeOf(context).width < 400 ||
        MediaQuery.textScalerOf(context).scale(16) > 19;
    final usage = _usage;
    final files = _files;
    String size(int? bytes) => bytes == null ? '…' : fileSizeText(bytes);
    Widget part(String key, IconData icon, String title, String hint, int? b) =>
        ListTile(
          key: ValueKey('storage-$key'),
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(compact ? '$hint\n${size(b)}' : hint),
          trailing: compact
              ? null
              : Text(size(b), style: theme.textTheme.bodyMedium),
        );
    Widget kind(ChatFileKind kind, IconData icon, String title) {
      final count = files?[kind] ?? (count: 0, bytes: 0);
      return ListTile(
        key: ValueKey('storage-kind-${kind.name}'),
        leading: compact ? null : Icon(icon),
        title: Text(title),
        subtitle: Text(
          files == null
              ? '…'
              : strings.storageFileCount(
                  count.count,
                  fileSizeText(count.bytes),
                ),
        ),
        trailing: TextButton(
          key: ValueKey('storage-remove-${kind.name}'),
          onPressed: _busy || files == null || count.count == 0
              ? null
              : () => _remove(kind, title),
          child: Text(strings.storageRemove),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(strings.storage)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  usage == null
                      ? '…'
                      : fileSizeText(
                          usage.messages + usage.files + usage.other,
                        ),
                  key: const ValueKey('storage-total'),
                  style: theme.textTheme.headlineMedium,
                ),
                Text(
                  strings.storageTotalHint,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  child: ListTile(
                    key: const ValueKey('auto-receive'),
                    title: Text(strings.autoReceive),
                    subtitle: Text(
                      widget.hub.autoReceiveMiB == 0
                          ? strings.autoReceiveOff
                          : '< ${widget.hub.autoReceiveMiB} MiB',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _busy ? null : _selectLimit,
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Column(
                    children: [
                      part(
                        'messages',
                        Icons.chat_bubble_outline_rounded,
                        strings.storageMessages,
                        strings.storageMessagesHint,
                        usage?.messages,
                      ),
                      part(
                        'files',
                        Icons.perm_media_outlined,
                        strings.storageFiles,
                        strings.storageFilesHint,
                        usage?.files,
                      ),
                      part(
                        'other',
                        Icons.settings_suggest_outlined,
                        strings.storageOther,
                        strings.storageOtherHint,
                        usage?.other,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  strings.storageFreeTitle,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  strings.storageFreeHint,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                if (_busy) const LinearProgressIndicator(),
                const SizedBox(height: 12),
                Card(
                  child: Column(
                    children: [
                      kind(
                        ChatFileKind.media,
                        Icons.photo_library_outlined,
                        strings.storageMedia,
                      ),
                      kind(
                        ChatFileKind.files,
                        Icons.insert_drive_file_outlined,
                        strings.sharedFiles,
                      ),
                      kind(
                        ChatFileKind.voice,
                        Icons.mic_none_rounded,
                        strings.sharedVoice,
                      ),
                    ],
                  ),
                ),
                if (_packs.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Text(strings.voicePacks, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 12),
                  Card(
                    child: Column(
                      children: [
                        for (final pack in _packs)
                          ListTile(
                            key: ValueKey('speech-pack-${pack['name']}'),
                            leading: const Icon(Icons.translate_rounded),
                            title: Text(pack['languages'] as String),
                            subtitle: Text(fileSizeText(pack['bytes'] as int)),
                            trailing: IconButton(
                              tooltip: strings.storageRemove,
                              onPressed: () => _removePack(pack),
                              icon: const Icon(Icons.delete_outline_rounded),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
