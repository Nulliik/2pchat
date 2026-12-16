import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

/// A round "1" inside a caption field: the media may be opened only once.
class ViewOnceButton extends StatelessWidget {
  const ViewOnceButton({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = value ? colors.onPrimary : colors.onSurfaceVariant;
    return IconButton(
      tooltip: AppLocalizations.of(context).attachmentViewOnce,
      isSelected: value,
      onPressed: () => onChanged(!value),
      icon: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 24,
        height: 24,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: value ? colors.primary : Colors.transparent,
          border: Border.all(
            color: value ? colors.primary : colors.onSurfaceVariant,
            width: 1.5,
          ),
        ),
        child: Text(
          '1',
          style: TextStyle(
            color: foreground,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            height: 1,
          ),
        ),
      ),
    );
  }
}
