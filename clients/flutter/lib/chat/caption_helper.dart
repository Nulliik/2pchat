import 'package:material_ui/material_ui.dart';

/// Shown above the caption of a file before it is sent, for example the
/// members to mention in a group. [focus] is the caption's.
typedef CaptionHelper = Widget Function(
  TextEditingController caption,
  FocusNode focus,
);
