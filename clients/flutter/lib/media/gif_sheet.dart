import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../messenger/file_transfer_files.dart';
import 'media_image.dart';
import 'saved_gifs.dart';

/// Chooses one of the saved GIFs to send; GIFs are added and removed here too.
Future<SavedGif?> chooseSavedGif(BuildContext context, SavedGifs gifs) =>
    showModalBottomSheet<SavedGif>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: .7,
        child: SavedGifSheet(gifs: gifs),
      ),
    );

/// Keeps the GIF of a message among the saved ones and says how it went.
Future<void> saveGif(
  BuildContext context,
  SavedGifs gifs,
  Future<Uint8List?> Function() load,
) async {
  final strings = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  var saved = false;
  try {
    final data = await load();
    saved = data != null && await gifs.add(data);
  } catch (_) {
    saved = false;
  }
  if (saved) Haptics.done();
  messenger?.showSnackBar(
    SnackBar(content: Text(saved ? strings.gifSaved : strings.gifNotSupported)),
  );
}

class SavedGifSheet extends StatefulWidget {
  const SavedGifSheet({super.key, required this.gifs});

  final SavedGifs gifs;

  @override
  State<SavedGifSheet> createState() => _SavedGifSheetState();
}

class _SavedGifSheetState extends State<SavedGifSheet> {
  bool _busy = false;

  Future<void> _add() async {
    final strings = AppLocalizations.of(context);
    setState(() => _busy = true);
    var refused = false;
    try {
      for (final source in await chooseFiles(mimeType: 'image/gif')) {
        try {
          final file = File(source.path);
          final fits = await file.length() <= SavedGifs.maxBytes;
          if (!fits || !await widget.gifs.add(await file.readAsBytes())) {
            refused = true;
          }
        } finally {
          await source.discard();
        }
      }
    } catch (_) {
      refused = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (refused && mounted) await _tell(strings.gifNotSupported);
  }

  // A snack bar would be under the sheet.
  Future<void> _tell(String text) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(text),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    ),
  );

  Future<void> _menu(SavedGif gif) async {
    final strings = AppLocalizations.of(context);
    Haptics.press();
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        contentPadding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        content: SizedBox(
          width: 280,
          height: 280,
          child: _GifPicture(gifs: widget.gifs, gif: gif, fit: BoxFit.contain),
        ),
        actions: [
          TextButton(
            key: const ValueKey('gif-remove'),
            onPressed: () => Navigator.pop(context, 'remove'),
            child: Text(strings.gifRemove),
          ),
          FilledButton(
            key: const ValueKey('gif-send'),
            onPressed: () => Navigator.pop(context, 'send'),
            child: Text(strings.gifSend),
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'send':
        Navigator.pop(context, gif);
      case 'remove':
        await widget.gifs.remove(gif);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.gifs,
      builder: (context, _) {
        final gifs = widget.gifs.gifs;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      strings.savedGifs,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('gif-add'),
                    tooltip: strings.gifAdd,
                    onPressed: _busy ? null : _add,
                    icon: const Icon(Icons.add_rounded),
                  ),
                ],
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            Expanded(
              child: gifs.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.gif_box_outlined,
                              size: 40,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              strings.savedGifsEmpty,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyLarge,
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              key: const ValueKey('gif-add-first'),
                              onPressed: _busy ? null : _add,
                              icon: const Icon(Icons.add_rounded),
                              label: Text(strings.gifAdd),
                            ),
                          ],
                        ),
                      ),
                    )
                  : GridView.extent(
                      maxCrossAxisExtent: 140,
                      padding: const EdgeInsets.all(8),
                      mainAxisSpacing: 4,
                      crossAxisSpacing: 4,
                      children: [
                        for (final gif in gifs)
                          Semantics(
                            button: true,
                            label: strings.attachmentGif,
                            child: InkWell(
                              key: ValueKey('gif-${gif.id}'),
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => Navigator.pop(context, gif),
                              onLongPress: () => _menu(gif),
                              onSecondaryTap: () => _menu(gif),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: _GifPicture(
                                  gifs: widget.gifs,
                                  gif: gif,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _GifPicture extends StatelessWidget {
  const _GifPicture({required this.gifs, required this.gif, required this.fit});

  final SavedGifs gifs;
  final SavedGif gif;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: gifs.picture(gif),
    builder: (context, snapshot) => ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: switch (snapshot.data) {
        final bytes? => MediaImage(
          bytes,
          fit: fit,
          gaplessPlayback: true,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (_, _, _) =>
              const Center(child: Icon(Icons.broken_image_outlined)),
        ),
        null => null,
      },
    ),
  );
}
