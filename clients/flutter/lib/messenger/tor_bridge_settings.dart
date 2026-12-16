import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import 'messenger_hub.dart';
import 'tor_bridges.dart';

/// Chooses how Tor reaches its network before the route starts.
class TorBridgeChooser extends StatefulWidget {
  const TorBridgeChooser({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<TorBridgeChooser> createState() => _TorBridgeChooserState();
}

class _TorBridgeChooserState extends State<TorBridgeChooser> {
  final _custom = TextEditingController();
  TorBridgeSettings _settings = noTorBridges;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    widget.hub.bridges.load().then((settings) {
      if (!mounted) return;
      _custom.text = settings.custom.join('\n');
      setState(() => _settings = settings);
    }).catchError((Object _) {
      if (mounted) setState(() => _invalid = true);
    });
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  Future<void> _save(TorBridgeMode mode) async {
    var custom = _settings.custom;
    var invalid = false;
    if (mode == TorBridgeMode.custom) {
      try {
        custom = parseTorBridges(_custom.text);
        invalid = custom.isEmpty;
      } on FormatException {
        invalid = true;
      }
    }
    setState(() {
      _invalid = invalid && _custom.text.trim().isNotEmpty;
      _settings = (mode: mode, custom: invalid ? const [] : custom);
    });
    // Without valid lines nothing is saved, so Tor never silently connects
    // without the bridges the user asked for.
    if (!invalid) await widget.hub.bridges.save(_settings);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    String label(TorBridgeMode mode) => switch (mode) {
      TorBridgeMode.none => strings.torBridgesNone,
      TorBridgeMode.obfs4 => 'obfs4',
      TorBridgeMode.snowflake => 'Snowflake',
      TorBridgeMode.custom => strings.torBridgesCustom,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(strings.torBridgesHint),
        if (_invalid && _settings.mode != TorBridgeMode.custom)
          Text(strings.torBridgesInvalid),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final mode in TorBridgeMode.values)
              ChoiceChip(
                key: ValueKey('bridge-${mode.name}'),
                label: Text(label(mode)),
                selected: _settings.mode == mode,
                onSelected: (_) => _save(mode),
              ),
          ],
        ),
        if (_settings.mode == TorBridgeMode.custom) ...[
          const SizedBox(height: 8),
          TextField(
            enableIMEPersonalizedLearning:
                !KeyboardPrivacyScope.of(context).enabled,
            key: const ValueKey('bridge-lines'),
            controller: _custom,
            minLines: 2,
            maxLines: 6,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: strings.torBridgesLines,
              errorText: _invalid ? strings.torBridgesInvalid : null,
            ),
            onChanged: (_) => _save(TorBridgeMode.custom),
          ),
        ],
      ],
    );
  }
}
