import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../media/media_files.dart';
import '../messenger/file_transfer_files.dart';
import '../messenger/messenger_hub.dart';
import '../pictures/cutout_page.dart';
import '../pictures/picture_edit.dart';
import '../pictures/picture_editor.dart';
import 'builtin_stickers.dart';
import 'sticker_animation.dart';
import 'sticker_packs.dart';

/// Chooses a sticker to send; packs are managed here too.
Future<StickerChoice?> chooseSticker(BuildContext context, MessengerHub hub) =>
    showModalBottomSheet<StickerChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) =>
          FractionallySizedBox(heightFactor: .7, child: StickerSheet(hub: hub)),
    );

/// The picture of a sticker of a pack.
class StickerPicture extends StatelessWidget {
  const StickerPicture({super.key, required this.load, this.side = 72});

  final Future<Uint8List?> load;
  final double side;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: load,
    builder: (context, snapshot) => SizedBox.square(
      dimension: side,
      child: switch (snapshot.data) {
        final bytes? => Image.memory(
          bytes,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
        ),
        null => null,
      },
    ),
  );
}

/// A pack's cover: the first frame of a sticker with
/// its transparent margins cut off, fitted whole into a square, so that
/// every cover looks the same size whatever the sticker's own padding.
class PackCover extends StatelessWidget {
  const PackCover({super.key, required this.load, required this.side});

  final Future<Uint8List?> load;
  final double side;

  /// Trimmed covers, kept as long as the picture they came from.
  static final _trimmed = Expando<Future<_Trimmed?>>();

  /// The longest side a cover is decoded at, enough for a 2x tab.
  static const _decodeSide = 128;

  static Future<_Trimmed?> _trim(Future<Uint8List?> load) async {
    final bytes = await load;
    if (bytes == null) return null;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final longest = descriptor.width > descriptor.height
          ? descriptor.width
          : descriptor.height;
      final scale = longest > _decodeSide ? _decodeSide / longest : 1.0;
      final codec = await descriptor.instantiateCodec(
        targetWidth: (descriptor.width * scale).round().clamp(1, _decodeSide),
        targetHeight: (descriptor.height * scale).round().clamp(1, _decodeSide),
      );
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final width = image.width, height = image.height;
      var left = width, top = height, right = -1, bottom = -1;
      if (pixels != null) {
        for (var y = 0; y < height; y++) {
          for (var x = 0; x < width; x++) {
            // Nearly invisible edges do not count as the sticker.
            if (pixels.getUint8((y * width + x) * 4 + 3) > 24) {
              if (x < left) left = x;
              if (x > right) right = x;
              if (y < top) top = y;
              if (y > bottom) bottom = y;
            }
          }
        }
      }
      final box = right < 0
          ? Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble())
          : Rect.fromLTRB(
              left.toDouble(),
              top.toDouble(),
              right + 1.0,
              bottom + 1.0,
            );
      return (image: image, box: box);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _trimmed[load] ??= _trim(load),
    builder: (context, snapshot) => SizedBox.square(
      dimension: side,
      child: switch (snapshot.data) {
        final trimmed? => CustomPaint(painter: _CoverPainter(trimmed)),
        null when snapshot.connectionState == ConnectionState.done =>
          const Icon(Icons.broken_image_outlined),
        null => null,
      },
    ),
  );
}

typedef _Trimmed = ({ui.Image image, Rect box});

class _CoverPainter extends CustomPainter {
  _CoverPainter(this.trimmed);

  final _Trimmed trimmed;

  @override
  void paint(Canvas canvas, Size size) {
    final box = trimmed.box;
    final fitted = applyBoxFit(BoxFit.contain, box.size, size).destination;
    final place = Alignment.center.inscribe(fitted, Offset.zero & size);
    canvas.drawImageRect(
      trimmed.image,
      box,
      place,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_CoverPainter old) => old.trimmed != trimmed;
}

class StickerSheet extends StatefulWidget {
  const StickerSheet({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<StickerSheet> createState() => _StickerSheetState();
}

class _StickerSheetState extends State<StickerSheet> {
  StickerPacks get _packs => widget.hub.stickers;

  /// A built-in pack's name, or the key of a pack.
  static const _recentTab = 'recent';
  static const _favoritesTab = 'favorites';
  String _open = _recentTab;
  final _search = TextEditingController();
  bool _busy = false;
  int _batchTotal = 0;
  int _batchDone = 0;

  /// The tiles of the open pack, to find the one under a finger.
  final _tiles = <String, GlobalKey>{};

  /// The sticker held big while the finger is down.
  final _peeked = ValueNotifier<StickerChoice?>(null);
  OverlayEntry? _peek;
  bool _peekMoved = false;

  @override
  void dispose() {
    _endPeek();
    _peeked.dispose();
    _search.dispose();
    super.dispose();
  }

  static String _id(StickerChoice choice) => switch (choice.builtin) {
    final builtin? => 'builtin-${builtin.pack}-${builtin.id}',
    null => '${choice.pack!.key}-${choice.sticker!.id}',
  };

  StickerChoice? _under(Offset position, List<StickerChoice> shown) {
    for (final choice in shown) {
      final box =
          _tiles[_id(choice)]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      if ((box.localToGlobal(Offset.zero) & box.size).contains(position)) {
        return choice;
      }
    }
    return null;
  }

  void _startPeek(Offset position, List<StickerChoice> shown) {
    final choice = _under(position, shown);
    if (choice == null) return;
    final strings = AppLocalizations.of(context);
    Haptics.press();
    _peekMoved = false;
    _peeked.value = choice;
    _peek = OverlayEntry(
      builder: (_) => IgnorePointer(
        child: ValueListenableBuilder(
          valueListenable: _peeked,
          builder: (context, choice, _) => ColoredBox(
            color: Colors.black.withValues(alpha: .32),
            child: choice == null
                ? null
                : _StickerLook(
                    key: ValueKey('sticker-peek-${_id(choice)}'),
                    emoji: choice.builtin?.emoji ?? choice.sticker!.emoji,
                    picture: _bigPicture(choice),
                    actions: _peekActionHints(choice, strings),
                  ),
          ),
        ),
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(_peek!);
  }

  void _movePeek(Offset position, List<StickerChoice> shown) {
    final choice = _under(position, shown);
    final current = _peeked.value;
    if (choice == null || current == null || _id(choice) == _id(current)) {
      return;
    }
    Haptics.select();
    _peekMoved = true;
    _peeked.value = choice;
  }

  /// Without sliding to another sticker, letting go opens what can be done
  /// with the held one.
  void _letGo() {
    final choice = _peeked.value;
    final moved = _peekMoved;
    _endPeek();
    if (!moved && choice != null) {
      _run(() => _stickerActions(choice));
    }
  }

  void _endPeek() {
    _peek?.remove();
    _peek?.dispose();
    _peek = null;
    _peeked.value = null;
  }

  Widget _bigPicture(StickerChoice choice) => switch (choice.builtin) {
    final builtin? => BuiltinStickerPicture(builtin, side: _StickerLook.side),
    null => StickerPicture(
      load: _packs.picture(choice.sticker!),
      side: _StickerLook.side,
    ),
  };

  Future<void> _run(Future<void> Function() action) async {
    final strings = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) await _tell(strings.stickerError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

  Future<void> _create() async {
    final strings = AppLocalizations.of(context);
    final title = await askText(
      context,
      title: strings.stickerPackNew,
      label: strings.stickerPackName,
      max: 40,
    );
    if (title == null) return;
    final key = await widget.hub.createStickerPack(title);
    if (!mounted) return;
    setState(() => _open = key);
    final pack = _packs.pack(key);
    if (pack != null) await _addPictures(pack);
  }

  Future<void> _import() async {
    final source = await chooseFile();
    if (source == null) return;
    try {
      await _packs.installFile(source.path);
    } finally {
      await source.discard();
    }
    if (mounted) setState(() => _open = _packs.packs.last.key);
  }

  Future<void> _rename(StickerPack pack) async {
    final strings = AppLocalizations.of(context);
    final title = await askText(
      context,
      title: strings.stickerPackRename,
      label: strings.stickerPackName,
      initial: pack.title,
      max: 40,
    );
    if (title != null) await _packs.rename(pack.key, title);
  }

  Future<void> _remove(StickerPack pack) async {
    final strings = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.stickerPackRemove),
        content: Text(pack.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.stickerPackRemove),
          ),
        ],
      ),
    );
    if (sure != true) return;
    if (mounted) setState(() => _open = 'moods');
    await _packs.remove(pack.key);
  }

  Future<void> _addPictures(StickerPack pack) async {
    final sources = await chooseFiles(mimeType: 'sticker-source');
    final supported = <ChosenFile>[];
    for (final source in sources) {
      if (_isStickerSource(source.name)) {
        supported.add(source);
      } else {
        await source.discard();
      }
    }
    if (supported.isEmpty) return;
    if (!mounted) {
      for (final source in supported) {
        await source.discard();
      }
      return;
    }
    setState(() {
      _batchTotal = supported.length;
      _batchDone = 0;
    });
    try {
      for (final source in supported) {
        if (!mounted) {
          await source.discard();
          continue;
        }
        await _addPicture(pack, source);
        if (mounted) setState(() => _batchDone++);
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchTotal = 0;
          _batchDone = 0;
        });
      }
    }
  }

  bool _isStickerSource(String name) {
    if (isVideoName(name)) return true;
    final extension = name.contains('.')
        ? name.substring(name.lastIndexOf('.')).toLowerCase()
        : '';
    return const {
      '.png',
      '.jpg',
      '.jpeg',
      '.webp',
      '.gif',
      '.bmp',
      '.heic',
      '.heif',
    }.contains(extension);
  }

  Future<void> _addPicture(StickerPack pack, ChosenFile source) async {
    if (!mounted) {
      await source.discard();
      return;
    }
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    void tell(String text) =>
        messenger?.showSnackBar(SnackBar(content: Text(text)));
    try {
      // A phone video takes a while: the user sees that something happens.
      final animated = await _making(
        isVideoName(source.name)
            ? animateVideo(widget.hub.engine, source.path)
            : _animated(source.path),
      );
      if (animated != null) {
        final emoji = await _askEmoji();
        if (emoji != null) {
          await _packs.addWebP(pack.key, animated, emoji);
          Haptics.done();
          tell(strings.stickerAdded);
        }
        return;
      }
      final data = await File(source.path).readAsBytes();
      if (!mounted) return;
      await editPicture(
        context,
        data,
        square: true,
        action: AppLocalizations.of(context).editorNext,
        use: (edited) async {
          final image = await decodePicture(await edited.render(512));
          if (image == null || !mounted) return;
          final draw = await cutOut(context, image);
          if (draw == null) return;
          final emoji = await _askEmoji();
          if (emoji != null) {
            await _packs.addPicture(pack.key, draw, emoji);
            Haptics.done();
            tell(strings.stickerAdded);
          }
        },
      );
    } catch (_) {
      tell(strings.stickerError);
    } finally {
      await source.discard();
    }
  }

  /// Runs [work] under a note that a sticker is being made.
  Future<T> _making<T>(Future<T> work) async {
    if (!mounted) return work;
    final strings = AppLocalizations.of(context);
    final navigator = Navigator.of(context);
    var shown = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 3),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    _batchTotal > 1
                        ? '${strings.stickerMaking} ($_batchDone/$_batchTotal)'
                        : strings.stickerMaking,
                  ),
                ),
              ],
            ),
          ),
        ),
      ).whenComplete(() => shown = false),
    );
    try {
      return await work;
    } finally {
      if (shown) navigator.pop();
    }
  }

  /// A moving picture as a sticker; null if it does not move.
  Future<Uint8List?> _animated(String path) async {
    final file = File(path);
    if (await file.length() > 40 * 1024 * 1024) return null;
    return animatePicture(widget.hub.engine, await file.readAsBytes());
  }

  Future<String?> _askEmoji([String initial = '🙂']) async => mounted
      ? showDialog<String>(
          context: context,
          builder: (_) => _AskEmoji(initial: initial),
        )
      : null;

  Future<void> _stickerActions(StickerChoice choice) async {
    final strings = AppLocalizations.of(context);
    final action = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: .32),
      transitionDuration: const Duration(milliseconds: 150),
      pageBuilder: (context, _, _) => _StickerLook(
        key: ValueKey('sticker-actions-${_id(choice)}'),
        emoji: choice.builtin?.emoji ?? choice.sticker!.emoji,
        picture: _bigPicture(choice),
        actions: _peekActionButtons(choice, strings, context),
      ),
    );
    switch (action) {
      case 'send':
        if (mounted) Navigator.pop<StickerChoice>(context, choice);
      case 'favorite':
        await _packs.toggleFavorite(choice);
    }
  }

  List<Widget> _peekActionHints(
    StickerChoice choice,
    AppLocalizations strings,
  ) {
    final favorite = _packs.isFavorite(choice);
    return [
      _actionHint(Icons.send_rounded, strings.stickerSend),
      _actionHint(
        favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        favorite ? strings.stickerFavoriteRemove : strings.stickerFavoriteAdd,
      ),
    ];
  }

  Widget _actionHint(IconData icon, String label) => Tooltip(
    message: label,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 22),
          const SizedBox(width: 8),
          Text(label, style: Theme.of(context).textTheme.labelLarge),
        ],
      ),
    ),
  );

  List<Widget> _peekActionButtons(
    StickerChoice choice,
    AppLocalizations strings,
    BuildContext dialogContext,
  ) {
    final favorite = _packs.isFavorite(choice);
    return [
      TextButton.icon(
        key: const ValueKey('peek-send'),
        onPressed: () => Navigator.pop(dialogContext, 'send'),
        icon: const Icon(Icons.send_rounded),
        label: Text(strings.stickerSend),
      ),
      TextButton.icon(
        key: const ValueKey('peek-favorite'),
        onPressed: () => Navigator.pop(dialogContext, 'favorite'),
        icon: Icon(
          favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        ),
        label: Text(
          favorite ? strings.stickerFavoriteRemove : strings.stickerFavoriteAdd,
        ),
      ),
    ];
  }

  Future<void> _stickerMenu(StickerChoice choice) async {
    final strings = AppLocalizations.of(context);
    final pack = choice.pack;
    final sticker = choice.sticker;
    final editable = pack != null && sticker != null;
    final still = sticker == null ? false : await _still(sticker);
    if (!mounted) return;
    final action = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: .32),
      transitionDuration: const Duration(milliseconds: 150),
      pageBuilder: (context, _, _) {
        Widget button(String action, IconData icon, String label) => IconButton(
          key: ValueKey('sticker-$action'),
          tooltip: label,
          onPressed: () => Navigator.pop(context, action),
          icon: Icon(icon),
        );
        return _StickerLook(
          emoji: choice.builtin?.emoji ?? sticker!.emoji,
          picture: GestureDetector(
            onTap: () => Navigator.pop(context, 'send'),
            child: _bigPicture(choice),
          ),
          actions: [
            button('send', Icons.send_rounded, strings.stickerSend),
            if (editable) ...[
              button('left', Icons.arrow_back_rounded, strings.moveEarlier),
              button('right', Icons.arrow_forward_rounded, strings.moveLater),
              button(
                'emoji',
                Icons.emoji_emotions_outlined,
                strings.stickerEmoji,
              ),
            ],
            if (still)
              button('cut', Icons.auto_fix_high_rounded, strings.cutout),
            if (editable)
              button(
                'remove',
                Icons.delete_outline_rounded,
                strings.stickerRemove,
              ),
          ],
        );
      },
    );
    switch (action) {
      case 'send':
        if (mounted) Navigator.pop<StickerChoice>(context, choice);
      case 'left':
        await _packs.moveSticker(pack!.key, sticker!, -1);
      case 'right':
        await _packs.moveSticker(pack!.key, sticker!, 1);
      case 'emoji':
        final emoji = await _askEmoji(sticker!.emoji);
        if (emoji != null) await _packs.setEmoji(pack!.key, sticker, emoji);
      case 'cut':
        final data = await _packs.picture(sticker!);
        final image = data == null ? null : await decodePicture(data);
        if (image == null || !mounted) return;
        final draw = await cutOut(context, image);
        if (draw != null) await _packs.replace(pack!.key, sticker, draw);
      case 'remove':
        await _packs.removeSticker(pack!.key, sticker!);
    }
  }

  /// Whether a sticker does not move, so it can be edited.
  Future<bool> _still(PackSticker sticker) async {
    final data = await _packs.picture(sticker);
    if (data == null) return false;
    final codec = await ui.instantiateImageCodec(data);
    final still = codec.frameCount == 1;
    codec.dispose();
    return still;
  }

  Widget _tile(StickerChoice choice) => Semantics(
    button: true,
    label: choice.builtin?.emoji ?? choice.sticker!.emoji,
    child: InkWell(
      key: ValueKey('sticker-${_id(choice)}'),
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.pop<StickerChoice>(context, choice),
      onSecondaryTap: () => _run(() => _stickerMenu(choice)),
      child: switch (choice.builtin) {
        final builtin? => BuiltinStickerPicture(builtin),
        null => StickerPicture(
          key: ValueKey(choice.sticker!.meta),
          load: _packs.picture(choice.sticker!),
        ),
      },
    ),
  );

  /// Every pack tab is the same square, and its cover fills it whole.
  static const double _packTabSide = 56;
  static const double _packCoverSide = _packTabSide;

  Widget _packCover(String key) {
    if (key == _recentTab) {
      return const SizedBox.square(
        dimension: _packCoverSide,
        child: Icon(Icons.access_time_rounded, size: 24),
      );
    }
    if (key == _favoritesTab) {
      return const SizedBox.square(
        dimension: _packCoverSide,
        child: Icon(Icons.favorite_rounded, size: 24),
      );
    }
    final stickerPack = _packs.pack(key);
    if (stickerPack?.stickers.isNotEmpty == true) {
      return PackCover(
        load: _packs.picture(stickerPack!.stickers.first),
        side: _packCoverSide,
      );
    }
    final builtin = builtinStickers
        .where((sticker) => sticker.pack == key)
        .firstOrNull;
    if (builtin != null) {
      return SizedBox.square(
        dimension: _packCoverSide,
        child: BuiltinStickerPicture(builtin),
      );
    }
    return const SizedBox.square(
      dimension: _packCoverSide,
      child: Icon(Icons.add_photo_alternate_outlined, size: 24),
    );
  }

  Widget _packTab(String key, String title) {
    final scheme = Theme.of(context).colorScheme;
    final selected = key == _open;
    const radius = BorderRadius.all(Radius.circular(12));
    return Semantics(
      button: true,
      label: title,
      selected: selected,
      child: Tooltip(
        message: title,
        child: Material(
          key: ValueKey('pack-$title'),
          // No frame: only the open pack is highlighted.
          color: selected ? scheme.secondaryContainer : Colors.transparent,
          shape: const RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => setState(() => _open = key),
            child: SizedBox.square(
              dimension: _packTabSide,
              child: Center(child: _packCover(key)),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: _packs,
      builder: (context, _) {
        final pack = _packs.pack(_open);
        final recent = _open == _recentTab;
        final favorites = _open == _favoritesTab;
        final searching = _search.text.trim().isNotEmpty;
        final shown = searching
            ? searchStickersByEmoji(_search.text, _packs.packs)
            : recent
            ? _packs.recent
            : favorites
            ? _packs.favorites
            : <StickerChoice>[
                for (final sticker in builtinStickers)
                  if (sticker.pack == _open)
                    (pack: null, sticker: null, builtin: sticker),
                if (pack != null)
                  for (final sticker in pack.stickers)
                    (pack: pack, sticker: sticker, builtin: null),
              ];
        return Column(
          children: [
            SizedBox(
              height: 60,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final (key, title) in [
                    (_recentTab, strings.stickerRecent),
                    (_favoritesTab, strings.stickerFavorites),
                    for (final entry in builtinPackTitles.entries)
                      (entry.key, entry.value),
                    for (final pack in _packs.packs) (pack.key, pack.title),
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: Center(child: _packTab(key, title)),
                    ),
                  IconButton(
                    key: const ValueKey('pack-new'),
                    tooltip: strings.stickerPackNew,
                    onPressed: _busy ? null : () => _run(_create),
                    icon: const Icon(Icons.add_rounded),
                  ),
                  IconButton(
                    tooltip: strings.stickerPackImport,
                    onPressed: _busy ? null : () => _run(_import),
                    icon: const Icon(Icons.file_open_outlined),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: TextField(
                key: const ValueKey('sticker-search'),
                controller: _search,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: strings.stickerSearchEmoji,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: strings.stickerSearchClear,
                          onPressed: () {
                            _search.clear();
                            setState(() {});
                          },
                          icon: const Icon(Icons.close_rounded),
                        ),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            if (pack != null && !searching && !recent && !favorites)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        pack.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (_packs.packs.length > 1) ...[
                      IconButton(
                        key: const ValueKey('pack-earlier'),
                        tooltip: strings.moveEarlier,
                        onPressed: pack == _packs.packs.first
                            ? null
                            : () => _run(() => _packs.move(pack.key, -1)),
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                      IconButton(
                        key: const ValueKey('pack-later'),
                        tooltip: strings.moveLater,
                        onPressed: pack == _packs.packs.last
                            ? null
                            : () => _run(() => _packs.move(pack.key, 1)),
                        icon: const Icon(Icons.arrow_forward_rounded),
                      ),
                    ],
                    IconButton(
                      key: const ValueKey('pack-add'),
                      tooltip: strings.stickerFromPicture,
                      onPressed: _busy
                          ? null
                          : () => _run(() => _addPictures(pack)),
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                    ),
                    IconButton(
                      tooltip: strings.stickerPackRename,
                      onPressed: _busy ? null : () => _run(() => _rename(pack)),
                      icon: const Icon(Icons.edit_rounded),
                    ),
                    IconButton(
                      tooltip: strings.stickerPackRemove,
                      onPressed: _busy ? null : () => _run(() => _remove(pack)),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ],
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            Expanded(
              child: searching && shown.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          strings.stickerSearchEmpty,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                    )
                  : recent && shown.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          strings.stickerRecentEmpty,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                    )
                  : favorites && shown.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          strings.stickerFavoritesEmpty,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                    )
                  : pack != null && !searching && pack.stickers.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.add_photo_alternate_outlined,
                              size: 40,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              strings.stickerPackEmpty,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyLarge,
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              key: const ValueKey('pack-add-first'),
                              onPressed: _busy
                                  ? null
                                  : () => _run(() => _addPictures(pack)),
                              icon: const Icon(
                                Icons.add_photo_alternate_outlined,
                              ),
                              label: Text(strings.stickerFromPicture),
                            ),
                          ],
                        ),
                      ),
                    )
                  : GestureDetector(
                      onLongPressStart: (details) =>
                          _startPeek(details.globalPosition, shown),
                      onLongPressMoveUpdate: (details) =>
                          _movePeek(details.globalPosition, shown),
                      onLongPressEnd: (_) => _letGo(),
                      onLongPressCancel: _endPeek,
                      child: GridView.extent(
                        maxCrossAxisExtent: 96,
                        padding: const EdgeInsets.all(12),
                        children: [
                          for (final choice in shown)
                            KeyedSubtree(
                              key: _tiles.putIfAbsent(
                                _id(choice),
                                GlobalKey.new,
                              ),
                              child: _tile(choice),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// Stickers that fit the text being written. `whole` tells whether the text
/// was nothing else.
class StickerSuggestions extends StatelessWidget {
  const StickerSuggestions({
    super.key,
    required this.packs,
    required this.draft,
    required this.onChosen,
  });

  final StickerPacks packs;
  final ValueNotifier<TextEditingValue> draft;
  final void Function(StickerChoice choice, {required bool whole}) onChosen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([packs, draft]),
    builder: (context, _) {
      final text = draft.value.text;
      final found = suggestStickers(text, packs.packs);
      if (found.isEmpty) return const SizedBox.shrink();
      return SizedBox(
        height: 72,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          children: [
            for (final (:choice, :whole) in found)
              Semantics(
                button: true,
                label: choice.builtin?.emoji ?? choice.sticker!.emoji,
                child: InkWell(
                  key: ValueKey(
                    'suggest-${choice.builtin?.id ?? choice.sticker!.id}',
                  ),
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => onChosen(choice, whole: whole),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: switch (choice.builtin) {
                      final builtin? => BuiltinStickerPicture(
                        builtin,
                        side: 56,
                      ),
                      null => StickerPicture(
                        key: ValueKey(choice.sticker!.meta),
                        load: packs.picture(choice.sticker!),
                        side: 56,
                      ),
                    },
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// Stickers whose emoji is in [text], or whose built-in name begins with it.
List<({StickerChoice choice, bool whole})> suggestStickers(
  String text,
  List<StickerPack> packs, {
  int limit = 24,
}) {
  // With and without the mark that asks for a colored picture.
  String plain(String emoji) => emoji.replaceAll('\u{fe0f}', '').trim();
  final wanted = plain(text).toLowerCase();
  if (wanted.isEmpty) return const [];
  bool fits(String emoji) =>
      plain(emoji).isNotEmpty && wanted.contains(plain(emoji));
  return [
    for (final sticker in builtinStickers)
      if (fits(sticker.emoji) ||
          wanted.length >= 3 && sticker.id.startsWith(wanted))
        (
          choice: (pack: null, sticker: null, builtin: sticker),
          whole:
              wanted == plain(sticker.emoji) || sticker.id.startsWith(wanted),
        ),
    for (final pack in packs)
      for (final sticker in pack.stickers)
        if (fits(sticker.emoji))
          (
            choice: (pack: pack, sticker: sticker, builtin: null),
            whole: wanted == plain(sticker.emoji),
          ),
  ].take(limit).toList();
}

/// A sticker shown big over the screen, with no card under it: its emoji
/// above, and what can be done with it below.
class _StickerLook extends StatelessWidget {
  const _StickerLook({
    super.key,
    required this.emoji,
    required this.picture,
    this.actions = const [],
  });

  static const side = 240.0;

  final String emoji;
  final Widget picture;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      child: Align(
        alignment: const Alignment(0, -.5),
        child: TweenAnimationBuilder(
          tween: Tween(begin: .85, end: 1.0),
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          builder: (_, scale, child) =>
              Transform.scale(scale: scale, child: child),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (emoji.isNotEmpty)
                Material(
                  color: colors.surfaceContainerHighest,
                  shape: const StadiumBorder(),
                  elevation: 2,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: Text(emoji, style: const TextStyle(fontSize: 28)),
                  ),
                ),
              const SizedBox(height: 12),
              SizedBox.square(dimension: side, child: picture),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 16),
                Material(
                  color: colors.surfaceContainerHigh,
                  shape: const StadiumBorder(),
                  elevation: 2,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 4,
                      runSpacing: 4,
                      children: actions,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Chooses a pack to add a sticker to, or makes a new one. Returns its key.
Future<String?> choosePack(BuildContext context, MessengerHub hub) async {
  final strings = AppLocalizations.of(context);
  const fresh = '';
  final key = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(strings.stickerAdd),
      children: [
        for (final pack in hub.stickers.packs)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, pack.key),
            child: Text(pack.title),
          ),
        SimpleDialogOption(
          key: const ValueKey('pack-fresh'),
          onPressed: () => Navigator.pop(context, fresh),
          child: Text(strings.stickerPackNew),
        ),
      ],
    ),
  );
  if (key != fresh || !context.mounted) return key;
  final title = await askText(
    context,
    title: strings.stickerPackNew,
    label: strings.stickerPackName,
    max: 40,
  );
  return title == null ? null : hub.createStickerPack(title);
}

/// Asks for a short text; null if cancelled or empty.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  required int max,
  String initial = '',
}) => showDialog<String>(
  context: context,
  builder: (_) =>
      _AskText(title: title, label: label, max: max, initial: initial),
);

class _AskText extends StatefulWidget {
  const _AskText({
    required this.title,
    required this.label,
    required this.max,
    required this.initial,
  });

  final String title;
  final String label;
  final int max;
  final String initial;

  @override
  State<_AskText> createState() => _AskTextState();
}

class _AskEmoji extends StatefulWidget {
  const _AskEmoji({required this.initial});

  final String initial;

  @override
  State<_AskEmoji> createState() => _AskEmojiState();
}

class _AskEmojiState extends State<_AskEmoji> {
  static const _common = ['🙂', '😀', '😂', '❤️', '👍', '👎', '🎉', '🔥'];
  late final _text = TextEditingController(text: widget.initial);

  void _submit() {
    final emoji = _text.text.trim();
    if (emoji.isNotEmpty) Navigator.pop(context, emoji);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(AppLocalizations.of(context).sticker),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
              .enabled,
          key: const ValueKey('ask-emoji'),
          controller: _text,
          autofocus: true,
          maxLength: 8,
          decoration: InputDecoration(
            labelText: AppLocalizations.of(context).stickerEmoji,
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final emoji in _common)
              Semantics(
                button: true,
                label: emoji,
                child: IconButton(
                  key: ValueKey('emoji-$emoji'),
                  tooltip: emoji,
                  onPressed: () {
                    _text.text = emoji;
                    _submit();
                  },
                  icon: Text(emoji, style: const TextStyle(fontSize: 24)),
                ),
              ),
          ],
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(AppLocalizations.of(context).cancel),
      ),
      FilledButton(
        key: const ValueKey('ask-emoji-ok'),
        onPressed: _submit,
        child: Text(MaterialLocalizations.of(context).okButtonLabel),
      ),
    ],
  );
}

class _AskTextState extends State<_AskText> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _text.text.trim();
    if (text.isNotEmpty) Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context).enabled,
      key: const ValueKey('ask-text'),
      controller: _text,
      autofocus: true,
      maxLength: widget.max,
      decoration: InputDecoration(labelText: widget.label),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(AppLocalizations.of(context).cancel),
      ),
      FilledButton(
        key: const ValueKey('ask-ok'),
        onPressed: _submit,
        child: Text(MaterialLocalizations.of(context).okButtonLabel),
      ),
    ],
  );
}
