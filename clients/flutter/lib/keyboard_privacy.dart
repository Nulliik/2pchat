import 'package:material_ui/material_ui.dart';

bool keyboardPrivacyPreference(Map<String, Object?> preferences) =>
    preferences['incognitoKeyboard'] != false;

class KeyboardPrivacyScope extends InheritedWidget {
  const KeyboardPrivacyScope({
    super.key,
    required this.enabled,
    required this.supported,
    required this.onChanged,
    required super.child,
  });

  final bool enabled;
  final bool supported;
  final ValueChanged<bool> onChanged;

  static KeyboardPrivacyScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KeyboardPrivacyScope>() ??
      const KeyboardPrivacyScope._default();

  const KeyboardPrivacyScope._default()
    : enabled = false,
      supported = false,
      onChanged = _ignore,
      super(child: const SizedBox.shrink());

  static void _ignore(bool _) {}

  @override
  bool updateShouldNotify(KeyboardPrivacyScope oldWidget) =>
      enabled != oldWidget.enabled || supported != oldWidget.supported;
}
