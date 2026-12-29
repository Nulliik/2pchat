import 'package:material_ui/material_ui.dart';

import '../engine/engine_native.dart' show EngineFailure;
import '../keyboard_privacy.dart';
import '../l10n/app_localizations.dart';
import '../messenger/file_message.dart' show fileSizeText;
import 'speech_pack.dart';
import 'voice.dart';

class SpeechPacksPage extends StatefulWidget {
  const SpeechPacksPage({super.key, required this.playback});

  final VoicePlayback playback;

  static Future<void> open(BuildContext context, VoicePlayback playback) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => SpeechPacksPage(playback: playback)),
      );

  @override
  State<SpeechPacksPage> createState() => _SpeechPacksPageState();
}

class _SpeechPacksPageState extends State<SpeechPacksPage> {
  final _busy = <String>{};
  final _search = TextEditingController();
  late Future<List<SpeechPack>> _catalog;
  String _locale = '';
  String _query = '';

  @override
  void initState() {
    super.initState();
    for (final entry in widget.playback.pendingDownloads.entries) {
      _watch(entry.key, entry.value, remove: false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context).toLanguageTag();
    if (_locale != locale) {
      _locale = locale;
      _catalog = SpeechPack.list(locale);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _change(SpeechPack pack) async {
    if (pack.bundled || _busy.contains(pack.name)) return;
    final remove = pack.installed;
    if (!await pack.confirm(context, remove: remove) || !mounted) return;
    await _watch(
      pack.name,
      remove
          ? widget.playback.removePack(pack.name)
          : widget.playback.downloadPack(pack.name, pack.path),
      remove: remove,
    );
  }

  Future<void> _watch(
    String name,
    Future<void> operation, {
    required bool remove,
  }) async {
    setState(() => _busy.add(name));
    try {
      await operation;
    } catch (error) {
      if (!mounted) return;
      final code = error is EngineFailure ? error.code : null;
      if (code == 'speech_canceled') return;
      final strings = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            remove
                ? strings.storageRemoveError
                : code == 'route'
                ? strings.voicePackNoRoute
                : strings.speechDownloadError,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy.remove(name);
          _catalog = SpeechPack.list(_locale);
        });
      }
    }
  }

  Widget _progress(SpeechPack pack) {
    final strings = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: widget.playback,
      builder: (context, _) {
        final done = widget.playback.packDone(pack.name);
        return Row(
          children: [
            SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: done == 0
                    ? null
                    : (done / pack.bytes).clamp(0, 1).toDouble(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                done == 0
                    ? strings.voiceDownloading
                    : '${fileSizeText(done)} / ${fileSizeText(pack.bytes)}',
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _row(SpeechPack pack) {
    final strings = AppLocalizations.of(context);
    final busy = _busy.contains(pack.name);
    final downloading = busy && !pack.installed;
    final size = fileSizeText(pack.installed ? pack.raw : pack.bytes);
    return Card(
      key: ValueKey('pack-${pack.name}'),
      child: ListTile(
        title: Text(pack.languages),
        subtitle: downloading
            ? _progress(pack)
            : Text(pack.bundled ? '${strings.speechBuiltIn} · $size' : size),
        trailing: pack.bundled
            ? const Icon(Icons.lock_outline_rounded)
            : downloading
            ? IconButton(
                key: ValueKey('cancel-pack-${pack.name}'),
                tooltip: strings.cancel,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => widget.playback.cancelPack(pack.name),
              )
            : busy
            ? const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : IconButton(
                tooltip: pack.installed
                    ? strings.storageRemove
                    : strings.groupDownload,
                icon: Icon(
                  pack.installed
                      ? Icons.delete_outline_rounded
                      : Icons.download_rounded,
                ),
                color: pack.installed
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.primary,
                onPressed: () => _change(pack),
              ),
        onTap: pack.bundled || busy ? null : () => _change(pack),
      ),
    );
  }

  Widget _list(List<SpeechPack> packs) {
    final strings = AppLocalizations.of(context);
    final matches = packs
        .where(
          (p) =>
              p.languages.toLowerCase().contains(_query) ||
              p.codes.contains(_query),
        )
        .toList();
    if (matches.isEmpty) return Center(child: Text(strings.messageSearchEmpty));
    final installed = matches.where((p) => !p.bundled && p.installed).toList();
    final available = matches.where((p) => !p.installed).toList();
    final used = installed.fold<int>(0, (total, p) => total + p.raw);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
      child: Text(text, style: Theme.of(context).textTheme.titleSmall),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        for (final p in matches.where((p) => p.bundled)) _row(p),
        if (installed.isNotEmpty) ...[
          heading('${strings.speechInstalled} · ${fileSizeText(used)}'),
          for (final p in installed) _row(p),
        ],
        if (available.isNotEmpty) ...[
          heading(strings.speechAvailable),
          for (final p in available) _row(p),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 68,
        title: Text(strings.speechTitle, maxLines: 2),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: TextField(
                    controller: _search,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(
                      context,
                    ).enabled,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded),
                      hintText: strings.speechSearch,
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: MaterialLocalizations.of(context)
                                  .deleteButtonTooltip,
                              onPressed: () => setState(() {
                                _search.clear();
                                _query = '';
                              }),
                              icon: const Icon(Icons.close_rounded),
                            ),
                    ),
                    onChanged: (value) =>
                        setState(() => _query = value.trim().toLowerCase()),
                  ),
                ),
                Expanded(
                  child: FutureBuilder<List<SpeechPack>>(
                    future: _catalog,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Center(
                          child: TextButton.icon(
                            icon: const Icon(Icons.refresh_rounded),
                            label: Text(strings.retry),
                            onPressed: () => setState(
                              () => _catalog = SpeechPack.list(_locale),
                            ),
                          ),
                        );
                      }
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      return _list(snapshot.requireData);
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
