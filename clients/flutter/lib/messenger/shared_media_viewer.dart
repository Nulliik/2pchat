import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../media/media_image.dart';

typedef SharedMediaEntry = ({
  String key,
  String name,
  String subtitle,
  Object source,
  bool video,
  Future<Uint8List?> Function() load,
  Future<void> Function()? play,
});

/// Browses adjacent media entries and can return the source message to open.
class SharedMediaViewer extends StatefulWidget {
  const SharedMediaViewer({
    super.key,
    required this.items,
    required this.initialIndex,
  });

  final List<SharedMediaEntry> items;
  final int initialIndex;

  @override
  State<SharedMediaViewer> createState() => _SharedMediaViewerState();
}

class _SharedMediaViewerState extends State<SharedMediaViewer> {
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final item = widget.items[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              item.subtitle,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Colors.white70),
            ),
          ],
        ),
        actions: [
          IconButton(
            key: const ValueKey('shared-media-source'),
            tooltip: strings.sharedOpenMessage,
            onPressed: () => Navigator.pop(context, item.source),
            icon: const Icon(Icons.chat_bubble_outline_rounded),
          ),
        ],
      ),
      body: PageView.builder(
        key: const ValueKey('shared-media-pages'),
        controller: _pages,
        itemCount: widget.items.length,
        onPageChanged: (index) => setState(() => _index = index),
        itemBuilder: (context, index) {
          final entry = widget.items[index];
          return _SharedMediaPage(
            key: ValueKey(entry.key),
            item: entry,
            playLabel: strings.sharedPlayVideo,
          );
        },
      ),
      bottomNavigationBar: widget.items.length > 1
          ? Container(
              color: Colors.black,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    strings.sharedMediaPosition(
                      _index + 1,
                      widget.items.length,
                    ),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: Colors.white70),
                  ),
                ),
              ),
            )
          : null,
    );
  }
}

class _SharedMediaPage extends StatefulWidget {
  const _SharedMediaPage({
    super.key,
    required this.item,
    required this.playLabel,
  });

  final SharedMediaEntry item;
  final String playLabel;

  @override
  State<_SharedMediaPage> createState() => _SharedMediaPageState();
}

class _SharedMediaPageState extends State<_SharedMediaPage> {
  late Future<Uint8List?> _bytes = widget.item.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      final play = widget.item.play;
      if (bytes == null) {
        if (snapshot.hasError) {
          final strings = AppLocalizations.of(context);
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.broken_image_outlined, color: Colors.white70),
                const SizedBox(height: 12),
                Text(
                  strings.sharedMediaLoadFailed,
                  style: const TextStyle(color: Colors.white),
                  textAlign: TextAlign.center,
                ),
                TextButton(
                  onPressed: () => setState(() => _bytes = widget.item.load()),
                  child: Text(strings.retry),
                ),
              ],
            ),
          );
        }
        return Center(
          child: Semantics(
            liveRegion: true,
            label: AppLocalizations.of(context).sharedMediaLoading,
            child: const CircularProgressIndicator(),
          ),
        );
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          InteractiveViewer(
            minScale: 1,
            maxScale: 6,
            child: Center(
              child: MediaImage(
                bytes,
                fit: BoxFit.contain,
                zoomable: true,
                errorBuilder: (_, _, _) => const Icon(
                  Icons.broken_image_outlined,
                  color: Colors.white70,
                  size: 48,
                ),
              ),
            ),
          ),
          if (widget.item.video && play != null)
            Center(
              child: IconButton.filledTonal(
                key: const ValueKey('shared-video-play'),
                tooltip: widget.playLabel,
                onPressed: play,
                iconSize: 36,
                icon: const Icon(Icons.play_arrow_rounded),
              ),
            ),
        ],
      );
    },
  );
}
