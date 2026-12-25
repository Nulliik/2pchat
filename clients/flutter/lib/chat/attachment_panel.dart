import 'package:material_ui/material_ui.dart';

typedef AttachmentChoice = ({IconData icon, String label, VoidCallback? onTap});

/// Keep the same targets in local chats, direct messages and groups.
/// When labels grow, the row can scroll without shrinking the tap targets.
class AttachmentPanel extends StatelessWidget {
  const AttachmentPanel({super.key, required this.actions});
  final List<AttachmentChoice> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w600,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final scaler = MediaQuery.textScalerOf(context);
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: scaler,
        );
        double width = constraints.maxWidth / actions.length;
        for (final action in actions) {
          painter.text = TextSpan(text: action.label, style: style);
          painter.layout();
          if (painter.width + 10 > width) {
            width = painter.width.ceilToDouble() + 10;
          }
        }
        painter.dispose();
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final action in actions)
                SizedBox(
                  width: width,
                  child: _Choice(action: action, style: style, colors: colors),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.action,
    required this.style,
    required this.colors,
  });
  final AttachmentChoice action;
  final TextStyle? style;
  final ColorScheme colors;
  @override
  Widget build(BuildContext context) {
    final (background, foreground) = switch (action.icon) {
      Icons.videocam_outlined => (
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
      ),
      Icons.insert_drive_file_outlined => (
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      Icons.emoji_emotions_outlined => (
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      _ => (colors.primaryContainer, colors.onPrimaryContainer),
    };
    return Semantics(
      button: true,
      enabled: action.onTap != null,
      child: InkWell(
        onTap: action.onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  action.icon,
                  color: action.onTap == null ? colors.outline : foreground,
                  size: 24,
                ),
              ),
              const SizedBox(height: 6),
              Text(action.label, maxLines: 1, style: style),
            ],
          ),
        ),
      ),
    );
  }
}
