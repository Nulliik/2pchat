import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../chat/message_bubble.dart';
import '../l10n/app_localizations.dart';
import '../media/media_image.dart';
import '../messenger/file_transfer_files.dart';
import '../pictures/picture_editor.dart';
import 'chat_wallpapers.dart';
import 'wallpaper_presets.dart';

const _noWallpaper = 'none';
const _customPicture = 'custom';

/// Shows [wallpaper] behind [child]. Pictures of another person are decoded at
/// a limited size.
class WallpaperBackground extends StatelessWidget {
  const WallpaperBackground({
    super.key,
    required this.picture,
    required this.dim,
    required this.blur,
    required this.child,
  });

  final Uint8List? picture;
  final int dim;
  final bool blur;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bytes = picture;
    if (bytes == null) return child;
    Widget image = MediaImage(
      bytes,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
    if (blur) {
      image = ClipRect(
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: 12,
            sigmaY: 12,
            tileMode: TileMode.clamp,
          ),
          child: image,
        ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(child: image),
        ColoredBox(color: Colors.black.withValues(alpha: dim / 100)),
        child,
      ],
    );
  }
}

/// The wallpaper of one conversation.
class ChatWallpaperView extends StatelessWidget {
  const ChatWallpaperView({
    super.key,
    required this.wallpapers,
    required this.peer,
    required this.child,
  });

  final ChatWallpapers wallpapers;
  final String peer;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: wallpapers,
    builder: (context, _) {
      final wallpaper = wallpapers.of(peer);
      return FutureBuilder(
        future: wallpapers.picture(peer),
        builder: (context, snapshot) => WallpaperBackground(
          picture: wallpaper.meta.isEmpty ? null : snapshot.data,
          dim: wallpaper.dim,
          blur: wallpaper.blur,
          child: child,
        ),
      );
    },
  );
}

class WallpaperPage extends StatefulWidget {
  const WallpaperPage({
    super.key,
    required this.wallpapers,
    required this.peer,
    this.initial,
    this.picture,
    this.apply,
    this.localOnly = false,
  });

  final ChatWallpapers wallpapers;
  final String peer;

  /// Of something else than a contact: what it is now, and how to change it.
  final ChatWallpaper? initial;
  final Future<Uint8List?>? picture;
  final Future<void> Function({
    required Uint8List? png,
    required int dim,
    required bool blur,
  })?
  apply;
  final bool localOnly;

  @override
  State<WallpaperPage> createState() => _WallpaperPageState();
}

class _WallpaperPageState extends State<WallpaperPage> {
  late final _old = widget.initial ?? widget.wallpapers.of(widget.peer);
  late int _dim = _old.dim;
  late bool _blur = _old.blur;

  /// Null keeps the picture, empty removes it.
  Uint8List? _png;
  Uint8List? _shown;
  bool _busy = false;

  /// What is highlighted in the strip: [_noWallpaper], [_customPicture], a
  /// [WallpaperPreset], or null when the old picture came from elsewhere.
  Object? _chosen;

  @override
  void initState() {
    super.initState();
    _chosen = _old.meta.isEmpty ? _noWallpaper : _customPicture;
    (widget.picture ?? widget.wallpapers.picture(widget.peer)).then((picture) {
      if (mounted && _png == null) setState(() => _shown = picture);
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.editorError)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(Uint8List png, Object chosen) => setState(() {
    _png = png;
    _shown = png.isEmpty ? null : png;
    _chosen = chosen;
  });

  void _remove() {
    Haptics.select();
    _show(Uint8List(0), _noWallpaper);
  }

  Future<void> _choose() async {
    final source = await chooseProfileImage();
    if (source == null) return;
    try {
      final data = await File(source.path).readAsBytes();
      if (!mounted) return;
      final png = await editPicture(
        context,
        data,
        use: (edited) => edited.render(1080),
      );
      if (png != null && mounted) _show(png, _customPicture);
    } finally {
      await source.discard();
    }
  }

  Future<void> _preset(WallpaperPreset preset) async {
    final png = await renderWallpaperPreset(preset, const Size(540, 960));
    if (mounted) _show(png, preset);
  }

  Future<void> _apply({required bool forBoth}) async {
    if (widget.apply case final apply?) {
      await apply(png: _png, dim: _dim, blur: _blur);
      if (mounted) Navigator.pop(context);
      return;
    }
    await widget.wallpapers.set(
      widget.peer,
      png: _png,
      dim: _dim,
      blur: _blur,
      forBoth: forBoth,
    );
    if (mounted) Navigator.pop(context);
  }

  String _presetLabel(AppLocalizations strings, WallpaperPreset preset) =>
      switch (preset) {
        WallpaperPreset.aurora => strings.wallpaperPresetAurora,
        WallpaperPreset.siesta => strings.wallpaperPresetSiesta,
        WallpaperPreset.lagoon => strings.wallpaperPresetLagoon,
        WallpaperPreset.meadow => strings.wallpaperPresetMeadow,
        WallpaperPreset.geometry => strings.wallpaperPresetGeometry,
        WallpaperPreset.nocturne => strings.wallpaperPresetNocturne,
        WallpaperPreset.terrazzo => strings.wallpaperPresetTerrazzo,
        WallpaperPreset.zen => strings.wallpaperPresetZen,
      };

  Widget _choiceTile(
    BuildContext context, {
    Key? key,
    required String label,
    required Widget preview,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final colors = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).height < 560;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 10),
      child: Tooltip(
        message: label,
        child: Semantics(
          button: true,
          selected: selected,
          label: label,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: key,
              onTap: _busy ? null : onTap,
              borderRadius: BorderRadius.circular(18),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                width: compact ? 58 : 66,
                height: compact ? 72 : 88,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  color: selected
                      ? colors.primary
                      : colors.surfaceContainerHigh,
                  border: Border.all(
                    color: selected ? colors.primary : colors.outlineVariant,
                    width: selected ? 3 : 1,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      preview,
                      if (selected)
                        Align(
                          alignment: Alignment.bottomRight,
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.primary,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: colors.surface,
                                  width: 1.5,
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 13,
                                  color: colors.onPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _preview(BuildContext context, AppLocalizations strings) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_shown == null)
            const _NoWallpaperBackdrop()
          else
            WallpaperBackground(
              picture: _shown,
              dim: _dim,
              blur: _blur,
              child: const SizedBox.expand(),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surface.withValues(alpha: .88),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: colors.outlineVariant.withValues(alpha: .7),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Text(
                      strings.wallpaperSample,
                      textAlign: TextAlign.center,
                      style: text.labelMedium?.copyWith(
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: SingleChildScrollView(
                    reverse: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MessageBubble(
                          key: const ValueKey('wallpaper-sample-reply'),
                          text: strings.wallpaperSampleReply,
                          outgoing: true,
                          time: DateTime(2026, 1, 1, 9, 41),
                          status: strings.messageRead,
                        ),
                        MessageBubble(
                          key: const ValueKey('wallpaper-sample-followup'),
                          text: strings.wallpaperSampleFollowup,
                          outgoing: false,
                          time: DateTime(2026, 1, 1, 9, 42),
                          chips: const [(emoji: '❤️', count: 1, mine: false)],
                        ),
                        MessageBubble(
                          key: const ValueKey('wallpaper-sample-thanks'),
                          text: strings.wallpaperSampleThanks,
                          outgoing: true,
                          time: DateTime(2026, 1, 1, 9, 42),
                          status: strings.messageRead,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _settings(BuildContext context, AppLocalizations strings) {
    final colors = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).height < 560;
    final labelStyle = Theme.of(context).textTheme.labelLarge
        ?.copyWith(color: colors.onSurface);
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.outlineVariant),
      ),
      padding: const EdgeInsetsDirectional.only(
        start: 12,
        end: 4,
        top: 2,
        bottom: 2,
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(
                Icons.contrast_rounded,
                size: 20,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Text(strings.wallpaperDim, style: labelStyle),
              Expanded(
                child: Slider(
                  value: _dim.toDouble(),
                  max: ChatWallpaper.maxDim.toDouble(),
                  divisions: ChatWallpaper.maxDim,
                  label: '$_dim%',
                  onChanged: (value) => setState(() => _dim = value.round()),
                ),
              ),
              SizedBox(
                width: 40,
                child: Text(
                  '$_dim%',
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
              ),
            ],
          ),
          Row(
            children: [
              Icon(
                Icons.blur_on_rounded,
                size: 20,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(strings.wallpaperBlur, style: labelStyle)),
              Switch(
                value: _blur,
                materialTapTargetSize: compact
                    ? MaterialTapTargetSize.shrinkWrap
                    : MaterialTapTargetSize.padded,
                onChanged: (value) {
                  Haptics.select();
                  setState(() => _blur = value);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _panel(BuildContext context, AppLocalizations strings) {
    final colors = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).height < 560;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      padding: EdgeInsets.fromLTRB(16, compact ? 8 : 12, 16, compact ? 6 : 10),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: compact ? 72 : 88,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  _choiceTile(
                    context,
                    key: const ValueKey('wallpaper-none'),
                    label: strings.wallpaperRemove,
                    selected: _chosen == _noWallpaper,
                    onTap: _remove,
                    preview: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(context).scaffoldBackgroundColor,
                      ),
                      child: Center(
                        child: Icon(
                          Icons.not_interested_rounded,
                          size: 26,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  _choiceTile(
                    context,
                    key: const ValueKey('wallpaper-custom'),
                    label: strings.wallpaperChoose,
                    selected: _chosen == _customPicture,
                    onTap: () {
                      Haptics.select();
                      _run(_choose);
                    },
                    preview: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            colors.primaryContainer,
                            Color.alphaBlend(
                              colors.primary.withValues(alpha: .2),
                              colors.primaryContainer,
                            ),
                          ],
                        ),
                      ),
                      child: Center(
                        child: Icon(
                          Icons.add_photo_alternate_outlined,
                          size: 26,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ),
                  for (final preset in WallpaperPreset.values)
                    _choiceTile(
                      context,
                      key: ValueKey('wallpaper-${preset.name}'),
                      label: _presetLabel(strings, preset),
                      selected: _chosen == preset,
                      onTap: () {
                        Haptics.select();
                        _run(() => _preset(preset));
                      },
                      preview: CustomPaint(
                        painter: WallpaperPresetPainter(preset),
                      ),
                    ),
                ],
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: _shown == null
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: EdgeInsets.only(top: compact ? 4 : 10),
                      child: _settings(context, strings),
                    ),
            ),
            SizedBox(height: compact ? 4 : 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.apply == null) ...[
                  SizedBox(
                    height: compact ? 44 : 48,
                    child: OutlinedButton(
                      key: const ValueKey('wallpaper-me'),
                      onPressed: _busy
                          ? null
                          : () => _run(() => _apply(forBoth: false)),
                      child: Text(strings.wallpaperForMe),
                    ),
                  ),
                  SizedBox(height: compact ? 4 : 8),
                ],
                SizedBox(
                  height: compact ? 44 : 48,
                  child: FilledButton(
                    key: const ValueKey('wallpaper-both'),
                    onPressed: _busy
                        ? null
                        : () => _run(() => _apply(forBoth: true)),
                    child: Text(
                      widget.apply == null
                          ? strings.wallpaperForBoth
                          : widget.localOnly
                          ? strings.wallpaperForMe
                          : strings.profileSave,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings.wallpaper)),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: _preview(context, strings),
              ),
            ),
            _panel(context, strings),
          ],
        ),
      ),
    );
  }
}

class _NoWallpaperBackdrop extends StatelessWidget {
  const _NoWallpaperBackdrop();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: CustomPaint(
        painter: _DotPatternPainter(
          color: colors.outlineVariant.withValues(alpha: .7),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _DotPatternPainter extends CustomPainter {
  const _DotPatternPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    const step = 22.0;
    for (var y = step / 2; y < size.height; y += step) {
      for (var x = step / 2; x < size.width; x += step) {
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotPatternPainter oldDelegate) =>
      oldDelegate.color != color;
}
