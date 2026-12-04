import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../media/media_files.dart';
import '../messenger/file_transfer_files.dart';
import '../messenger/messenger_hub.dart';
import '../pictures/cutout_page.dart';
import '../pictures/picture_edit.dart';
import '../pictures/picture_editor.dart';
import 'builtin_stickers.dart';
import 'sticker_animation.dart';
import 'sticker_packs.dart';

/// A sticker the user chose: of a pack, or a drawn one.
typedef StickerChoice = ({
  StickerPack? pack,
  PackSticker? sticker,
  BuiltinSticker? builtin,
});

/// Chooses a sticker to send; packs are managed here too.
Future<StickerChoice?> chooseSticker(BuildContext context, MessengerHub hub) =>
    showModalBottomSheet<StickerChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: .7,
        child: StickerSheet(hub: hub),
      ),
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

class StickerSheet extends StatefulWidget {
  const StickerSheet({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<StickerSheet> createState() => _StickerSheetState();
}

class _StickerSheetState extends State<StickerSheet> {
  StickerPacks get _packs => widget.hub.stickers;

  /// A built-in pack's name, or the key of a pack.
  String _open = builtinPackTitles.keys.first;
  bool _busy = false;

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
    if (mounted) setState(() => _open = key);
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
    if (mounted) setState(() => _open = builtinPackTitles.keys.first);
    await _packs.remove(pack.key);
  }

  Future<void> _addPicture(StickerPack pack) async {
    final source = await chooseFile();
    if (source == null) return;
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
                Expanded(child: Text(strings.stickerMaking)),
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
      ? askText(
          context,
          title: AppLocalizations.of(context).sticker,
          label: AppLocalizations.of(context).stickerEmoji,
          initial: initial,
          max: 8,
        )
      : null;

  Future<void> _stickerMenu(StickerPack pack, PackSticker sticker) async {
    final strings = AppLocalizations.of(context);
    final still = await _still(sticker);
    if (!mounted) return;
    final action = await showDialog<String>(
      context: context,
      builder: (context) {
        Widget button(String action, IconData icon, String label) => IconButton(
          key: ValueKey('sticker-$action'),
          tooltip: label,
          onPressed: () => Navigator.pop(context, action),
          icon: Icon(icon),
        );
        return AlertDialog(
          title: Text(sticker.emoji),
          content: StickerPicture(load: _packs.picture(sticker), side: 200),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            button('left', Icons.arrow_back_rounded, strings.moveEarlier),
            button('right', Icons.arrow_forward_rounded, strings.moveLater),
            button('emoji', Icons.emoji_emotions_outlined, strings.stickerEmoji),
            if (still)
              button('cut', Icons.auto_fix_high_rounded, strings.cutout),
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
      case 'left':
        await _packs.moveSticker(pack.key, sticker, -1);
      case 'right':
        await _packs.moveSticker(pack.key, sticker, 1);
      case 'emoji':
        final emoji = await _askEmoji(sticker.emoji);
        if (emoji != null) await _packs.setEmoji(pack.key, sticker, emoji);
      case 'cut':
        final data = await _packs.picture(sticker);
        final image = data == null ? null : await decodePicture(data);
        if (image == null || !mounted) return;
        final draw = await cutOut(context, image);
        if (draw != null) await _packs.replace(pack.key, sticker, draw);
      case 'remove':
        await _packs.removeSticker(pack.key, sticker);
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

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: _packs,
      builder: (context, _) {
        final pack = _packs.pack(_open);
        final builtin = [
          for (final sticker in builtinStickers)
            if (sticker.pack == _open) sticker,
        ];
        return Column(
          children: [
            SizedBox(
              height: 56,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final (key, title) in [
                    for (final entry in builtinPackTitles.entries)
                      (entry.key, entry.value),
                    for (final pack in _packs.packs) (pack.key, pack.title),
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        key: ValueKey('pack-$title'),
                        label: Text(title),
                        selected: key == _open,
                        onSelected: (_) => setState(() => _open = key),
                      ),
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
            if (pack != null)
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
                      onPressed: _busy ? null : () => _run(() => _addPicture(pack)),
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
              child: pack != null && pack.stickers.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          strings.stickerPackEmpty,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : GridView.extent(
                      maxCrossAxisExtent: 96,
                      padding: const EdgeInsets.all(12),
                      children: [
                        for (final sticker in builtin)
                          Semantics(
                            button: true,
                            label: sticker.emoji,
                            child: InkWell(
                              key: ValueKey('sticker-${sticker.id}'),
                              borderRadius: BorderRadius.circular(16),
                              onTap: () => Navigator.pop<StickerChoice>(context, (
                                pack: null,
                                sticker: null,
                                builtin: sticker,
                              )),
                              child: CustomPaint(
                                painter: _BuiltinPainter(sticker),
                              ),
                            ),
                          ),
                        if (pack != null)
                          for (final sticker in pack.stickers)
                            Semantics(
                              button: true,
                              label: sticker.emoji,
                              child: InkWell(
                                key: ValueKey('sticker-${sticker.id}'),
                                borderRadius: BorderRadius.circular(16),
                                onTap: () => Navigator.pop<StickerChoice>(
                                  context,
                                  (pack: pack, sticker: sticker, builtin: null),
                                ),
                                onLongPress: () =>
                                    _run(() => _stickerMenu(pack, sticker)),
                                onSecondaryTap: () =>
                                    _run(() => _stickerMenu(pack, sticker)),
                                child: StickerPicture(
                                  key: ValueKey(sticker.meta),
                                  load: _packs.picture(sticker),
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
                      final builtin? => CustomPaint(
                        size: const Size.square(56),
                        painter: _BuiltinPainter(builtin),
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

class _BuiltinPainter extends CustomPainter {
  const _BuiltinPainter(this.sticker);

  final BuiltinSticker sticker;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(
      (size.width - size.shortestSide) / 2,
      (size.height - size.shortestSide) / 2,
    );
    paintBuiltinSticker(canvas, size.shortestSide, sticker);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BuiltinPainter old) => old.sticker != sticker;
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
