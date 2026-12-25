import 'package:material_ui/material_ui.dart';

/// Shared reading column for local, direct and group conversations.
const conversationWidth = 960.0;

/// The height of a composer field with one line, and of the place each
/// button beside it takes: they line up with that line however the field grows.
const composerHeight = 52.0;

/// A button beside the composer field, centred on its first line and staying
/// at the bottom when the field grows.
class ComposerSlot extends StatelessWidget {
  const ComposerSlot({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: composerHeight,
    child: Center(child: child),
  );
}

InputDecoration composerDecoration(BuildContext context, String hint) {
  final colors = Theme.of(context).colorScheme;
  const corners = BorderRadius.all(Radius.circular(24));
  return InputDecoration(
    hintText: hint,
    hintStyle: MediaQuery.sizeOf(context).width < 360
        ? Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: colors.onSurfaceVariant)
        : null,
    // A long hint on a narrow phone is cut, not wrapped.
    hintMaxLines: 1,
    counterText: '',
    // One line of text makes the field [composerHeight] high, whatever
    // the density of the platform.
    isDense: true,
    constraints: const BoxConstraints(minHeight: composerHeight),
    filled: true,
    fillColor: colors.surfaceContainerHigh,
    contentPadding: EdgeInsets.symmetric(
      horizontal: MediaQuery.sizeOf(context).width < 360 ? 10 : 18,
      vertical: 14,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: corners,
      borderSide: BorderSide(color: colors.outline),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: corners,
      borderSide: BorderSide(color: colors.primary),
    ),
    border: OutlineInputBorder(
      borderRadius: corners,
      borderSide: BorderSide(color: colors.outline),
    ),
  );
}
