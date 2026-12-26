import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../media/media_image.dart';

/// A view-once picture over the whole window, with its caption below. The
/// conversation never shows that caption, so this is the only place to read it.
class OneTimePicture extends StatelessWidget {
  const OneTimePicture({super.key, required this.bytes, required this.caption});

  final Uint8List bytes;
  final String caption;

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    child: SafeArea(
      child: Column(
        // Without this the picture is only as wide as the close button.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    maxScale: 6,
                    child: Center(
                      child: MediaImage(
                        bytes,
                        fit: BoxFit.contain,
                        zoomable: true,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          if (caption.isNotEmpty) OneTimeCaption(caption),
        ],
      ),
    ),
  );
}

/// The caption below an open view-once picture or video. A long one scrolls.
class OneTimeCaption extends StatelessWidget {
  const OneTimeCaption(this.caption, {super.key});

  final String caption;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .3,
    ),
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Text(
        caption,
        key: const ValueKey('one-time-caption'),
        style: Theme.of(context).textTheme.bodyLarge,
      ),
    ),
  );
}
