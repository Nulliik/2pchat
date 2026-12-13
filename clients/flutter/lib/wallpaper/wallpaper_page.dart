import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../chat/message_bubble.dart';
import '../l10n/app_localizations.dart';
import '../messenger/file_transfer_files.dart';
import '../pictures/picture_editor.dart';
import 'chat_wallpapers.dart';

/// The presets of the Kotlin client.
const _presets = <List<Color>>[
  [Color(0xFF0F172A), Color(0xFF3B0764), Color(0xFF1E1B4B)],
  [Color(0xFF064E3B), Color(0xFF022C22), Color(0xFF065F46)],
  [Color(0xFF4C1D95), Color(0xFF831843), Color(0xFF9A3412)],
  [Color(0xFF0F172A), Color(0xFF0891B2), Color(0xFF155E75)],
  [Color(0xFF1E293B), Color(0xFF0F172A), Color(0xFF334155)],
];

LinearGradient _gradient(List<Color> colors) => LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: colors,
);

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
    Widget image = Image.memory(
      bytes,
      fit: BoxFit.cover,
      cacheWidth: 1280,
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

  @override
  void initState() {
    super.initState();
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

  void _show(Uint8List png) => setState(() {
    _png = png;
    _shown = png.isEmpty ? null : png;
  });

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
      if (png != null && mounted) _show(png);
    } finally {
      await source.discard();
    }
  }

  Future<void> _preset(List<Color> colors) async {
    const size = Size(540, 960);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      Offset.zero & size,
      Paint()..shader = _gradient(colors).createShader(Offset.zero & size),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    picture.dispose();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (mounted) _show(png!.buffer.asUint8List());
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

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    Widget tile({
      required String label,
      required Widget child,
      required VoidCallback onTap,
    }) => Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: Tooltip(
        message: label,
        child: Material(
          color: colors.surfaceContainerHigh,
          clipBehavior: Clip.antiAlias,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: _busy ? null : onTap,
            child: SizedBox(width: 56, height: 72, child: child),
          ),
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(strings.wallpaper)),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: WallpaperBackground(
                picture: _shown,
                dim: _dim,
                blur: _blur,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: SingleChildScrollView(
                    reverse: true,
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MessageBubble(
                          text: strings.wallpaperSample,
                          outgoing: false,
                        ),
                        MessageBubble(
                          text: strings.wallpaperSampleReply,
                          outgoing: true,
                        ),
                        MessageBubble(
                          text: strings.wallpaperSampleFollowup,
                          outgoing: false,
                        ),
                        MessageBubble(
                          text: strings.wallpaperSampleThanks,
                          outgoing: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 72,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        tile(
                          label: strings.wallpaperRemove,
                          onTap: () => _show(Uint8List(0)),
                          child: const Icon(Icons.not_interested_rounded),
                        ),
                        tile(
                          label: strings.wallpaperChoose,
                          onTap: () => _run(_choose),
                          child: const Icon(Icons.add_photo_alternate_outlined),
                        ),
                        for (final (index, preset) in _presets.indexed)
                          tile(
                            label: '${strings.wallpaperPreset} ${index + 1}',
                            onTap: () => _run(() => _preset(preset)),
                            child: DecoratedBox(
                              key: ValueKey('wallpaper-$index'),
                              decoration: BoxDecoration(
                                gradient: _gradient(preset),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_shown != null) ...[
                    Row(
                      children: [
                        Text(strings.wallpaperDim),
                        Expanded(
                          child: Slider(
                            value: _dim.toDouble(),
                            max: ChatWallpaper.maxDim.toDouble(),
                            divisions: ChatWallpaper.maxDim,
                            label: '$_dim%',
                            onChanged: (value) =>
                                setState(() => _dim = value.round()),
                          ),
                        ),
                      ],
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _blur,
                      title: Text(strings.wallpaperBlur),
                      onChanged: (value) => setState(() => _blur = value),
                    ),
                  ],
                  const SizedBox(height: 8),
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: 8,
                    overflowSpacing: 8,
                    children: [
                      if (widget.apply == null)
                        TextButton(
                          key: const ValueKey('wallpaper-me'),
                          onPressed: _busy
                              ? null
                              : () => _run(() => _apply(forBoth: false)),
                          child: Text(strings.wallpaperForMe),
                        ),
                      FilledButton(
                        key: const ValueKey('wallpaper-both'),
                        onPressed: _busy
                            ? null
                            : () => _run(() => _apply(forBoth: true)),
                        child: Text(
                          widget.apply == null
                              ? strings.wallpaperForBoth
                              : strings.profileSave,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
