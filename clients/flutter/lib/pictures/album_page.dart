import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../chat/caption_helper.dart';
import '../messenger/file_transfer_files.dart';
import 'picture_editor.dart';

/// One file of an album. [png] replaces the file after editing.
typedef AlbumItem = ({ChosenFile file, Uint8List? png});

typedef AlbumDraft = ({List<AlbumItem> items, String caption});

/// Shows chosen pictures before they are sent together; null if cancelled.
class AlbumPage extends StatefulWidget {
  const AlbumPage({super.key, required this.files, this.captionHelper});

  final List<ChosenFile> files;
  final CaptionHelper? captionHelper;

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> {
  late final List<AlbumItem> _items = [
    for (final file in widget.files) (file: file, png: null),
  ];
  final _caption = TextEditingController();
  final _captionFocus = FocusNode();

  @override
  void dispose() {
    _caption.dispose();
    _captionFocus.dispose();
    super.dispose();
  }

  Future<void> _edit(int index) async {
    final item = _items[index];
    final strings = AppLocalizations.of(context);
    try {
      final data = item.png ?? await File(item.file.path).readAsBytes();
      if (!mounted) return;
      final png = await editPicture(
        context,
        data,
        use: (edited) => edited.render(2048),
      );
      if (png == null || !mounted) return;
      setState(() => _items[index] = (file: item.file, png: png));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(strings.editorError)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('${strings.album} (${_items.length})')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: GridView.extent(
                maxCrossAxisExtent: 200,
                padding: const EdgeInsets.all(12),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                children: [
                  for (final (index, item) in _items.indexed)
                    _tile(strings, index, item),
                ],
              ),
            ),
            ?widget.captionHelper?.call(_caption, _captionFocus),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      enableIMEPersonalizedLearning:
                          !KeyboardPrivacyScope.of(context).enabled,
                      key: const ValueKey('album-caption'),
                      controller: _caption,
                      focusNode: _captionFocus,
                      maxLength: 1000,
                      minLines: 1,
                      maxLines: 3,
                      decoration: InputDecoration(
                        hintText: strings.editorCaption,
                        counterText: '',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    key: const ValueKey('album-send'),
                    tooltip: strings.peerSend,
                    onPressed: () => Navigator.pop<AlbumDraft>(context, (
                      items: _items,
                      caption: _caption.text.trim(),
                    )),
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(AppLocalizations strings, int index, AlbumItem item) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: switch (item.png) {
            final png? => Image.memory(png, fit: BoxFit.cover, cacheWidth: 400),
            null => Image.file(
              File(item.file.path),
              fit: BoxFit.cover,
              cacheWidth: 400,
              errorBuilder: (_, _, _) => Center(child: Text(item.file.name)),
            ),
          },
        ),
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('album-$index'),
            onTap: () => _edit(index),
          ),
        ),
        if (_items.length > 1)
          Align(
            alignment: AlignmentDirectional.topEnd,
            child: IconButton.filledTonal(
              tooltip: strings.albumRemove,
              onPressed: () => setState(() => _items.removeAt(index)),
              icon: const Icon(Icons.close_rounded),
            ),
          ),
      ],
    ),
  );
}
