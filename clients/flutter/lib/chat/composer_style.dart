import 'package:material_ui/material_ui.dart';

InputDecoration composerDecoration(BuildContext context, String hint) {
  final colors = Theme.of(context).colorScheme;
  const corners = BorderRadius.all(Radius.circular(24));
  return InputDecoration(
    hintText: hint,
    counterText: '',
    filled: true,
    fillColor: colors.surfaceContainerHigh,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    enabledBorder: OutlineInputBorder(
      borderRadius: corners,
      borderSide: BorderSide(color: colors.outlineVariant),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: corners,
      borderSide: BorderSide(color: colors.primary),
    ),
    border: const OutlineInputBorder(borderRadius: corners),
  );
}
