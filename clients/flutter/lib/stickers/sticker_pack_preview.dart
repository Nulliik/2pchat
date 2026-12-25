import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import 'sticker_packs.dart';
import 'sticker_sheet.dart';

/// Opens a pack preview using the existing 2pchat dialog and sticker grid.
Future<bool> showStickerPackPreview({
  required BuildContext context,
  required Future<StickerPack> Function() load,
  Future<void> Function(StickerPack)? add,
  Future<void> Function(StickerPack)? discard,
  bool Function(String id)? isInstalled,
  required Future<Uint8List?> Function(PackSticker) picture,
}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _StickerPackPreviewDialog(
        load: load,
        add: add,
        discard: discard,
        isInstalled: isInstalled,
        picture: picture,
      ),
    ) ??
    false;

class _StickerPackPreviewDialog extends StatefulWidget {
  const _StickerPackPreviewDialog({
    required this.load,
    this.add,
    this.discard,
    this.isInstalled,
    required this.picture,
  });

  final Future<StickerPack> Function() load;
  final Future<void> Function(StickerPack)? add;
  final Future<void> Function(StickerPack)? discard;
  final bool Function(String id)? isInstalled;
  final Future<Uint8List?> Function(PackSticker) picture;

  @override
  State<_StickerPackPreviewDialog> createState() =>
      _StickerPackPreviewDialogState();
}

class _StickerPackPreviewDialogState extends State<_StickerPackPreviewDialog> {
  late Future<StickerPack> _loading;
  StickerPack? _pack;
  bool _adding = false;
  bool _added = false;
  bool _addFailed = false;

  @override
  void initState() {
    super.initState();
    _loading = widget.load().then((pack) {
      _pack = pack;
      return pack;
    });
  }

  @override
  void dispose() {
    final discard = widget.discard;
    if (!_added && discard != null) {
      final pack = _pack;
      if (pack != null) {
        unawaited(discard(pack));
      } else {
        unawaited(_loading.then<void>(discard, onError: (Object _) {}));
      }
    }
    super.dispose();
  }

  Future<void> _retry() async {
    setState(() {
      _pack = null;
      _addFailed = false;
      _loading = widget.load().then((pack) {
        _pack = pack;
        return pack;
      });
    });
  }

  Future<void> _addPack(StickerPack pack) async {
    setState(() {
      _adding = true;
      _addFailed = false;
    });
    try {
      await widget.add!(pack);
      _added = true;
      if (!mounted) return;
      Haptics.done();
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _adding = false;
          _addFailed = true;
        });
      }
    }
  }

  Widget _body(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return FutureBuilder<StickerPack>(
      future: _loading,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: IconButton(
                      key: const ValueKey('sticker-pack-preview-close'),
                      tooltip: MaterialLocalizations.of(context)
                          .closeButtonLabel,
                      onPressed: () => Navigator.of(context).pop(false),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
                  Text(strings.stickerError, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  TextButton.icon(
                    key: const ValueKey('sticker-pack-preview-retry'),
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(strings.retry),
                  ),
                ],
              ),
            ),
          );
        }
        final pack = snapshot.data;
        if (pack == null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: IconButton(
                    key: const ValueKey('sticker-pack-preview-close'),
                    tooltip: MaterialLocalizations.of(context).closeButtonLabel,
                    onPressed: () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
                const CircularProgressIndicator(),
                const SizedBox(height: 12),
                Text(strings.stickerPackLoading),
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 16, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          pack.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          pack.author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('sticker-pack-preview-close'),
                    tooltip: MaterialLocalizations.of(context).closeButtonLabel,
                    onPressed: _adding
                        ? null
                        : () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: GridView.extent(
                key: const ValueKey('sticker-pack-preview-grid'),
                maxCrossAxisExtent: 112,
                padding: const EdgeInsets.all(16),
                children: [
                  for (final sticker in pack.stickers)
                    Padding(
                      padding: const EdgeInsets.all(4),
                      child: Semantics(
                        image: true,
                        label: sticker.emoji.isEmpty
                            ? strings.sticker
                            : '${sticker.emoji} ${strings.sticker}',
                        child: StickerPicture(
                          key: ValueKey('preview-${sticker.id}'),
                          load: widget.picture(sticker),
                          side: 96,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_addFailed)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(24, 0, 24, 8),
                child: Text(
                  strings.stickerError,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (widget.add != null && widget.isInstalled?.call(pack.id) != true)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
                child: FilledButton.icon(
                  key: const ValueKey('sticker-pack-preview-add'),
                  onPressed: _adding ? null : () => _addPack(pack),
                  icon: _adding
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_rounded),
                  label: Text(strings.stickerPackAdd),
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final width = (size.width - 32).clamp(0.0, 480.0).toDouble();
    final height = (size.height - 48).clamp(120.0, 600.0).toDouble();
    return PopScope(
      canPop: !_adding,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: SizedBox(width: width, height: height, child: _body(context)),
      ),
    );
  }
}
