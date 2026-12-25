import 'package:material_ui/material_ui.dart';

import '../keyboard_privacy.dart';
import '../l10n/app_localizations.dart';
import 'messenger_hub.dart';
import 'tor_bridges.dart';

/// Chooses how Tor reaches its network. While Tor runs, the choice is applied
/// with a button, because that interrupts its connections.
class TorBridgeChooser extends StatefulWidget {
  const TorBridgeChooser({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<TorBridgeChooser> createState() => _TorBridgeChooserState();
}

class _TorBridgeChooserState extends State<TorBridgeChooser> {
  final _custom = TextEditingController();

  /// What is saved, or null if that is unknown or damaged.
  TorBridgeSettings? _saved;
  TorBridgeMode? _mode;
  bool _loaded = false;
  bool _applying = false;
  Future<void> _saving = Future.value();

  @override
  void initState() {
    super.initState();
    widget.hub.bridges
        .load()
        .then((settings) {
          if (!mounted) return;
          _custom.text = settings.custom.join('\n');
          setState(() {
            _saved = settings;
            _mode = settings.mode;
            _loaded = true;
          });
        })
        .catchError((Object _) {
          if (mounted) setState(() => _loaded = true);
        });
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  /// What is wrong with the entered lines, or null.
  String? _problem(AppLocalizations strings) {
    try {
      return parseTorBridges(_custom.text).isEmpty
          ? strings.torBridgesEmpty
          : null;
    } on FormatException catch (error) {
      final line = error.offset;
      return line == null
          ? strings.torBridgesInvalid
          : strings.torBridgesInvalidLine(line);
    }
  }

  Future<void> _save(TorBridgeMode mode) async {
    var custom = _saved?.custom ?? const <String>[];
    var valid = true;
    if (mode == TorBridgeMode.custom) {
      try {
        custom = parseTorBridges(_custom.text);
        valid = custom.isNotEmpty;
      } on FormatException {
        valid = false;
      }
    }
    final settings = (mode: mode, custom: custom);
    setState(() {
      _mode = mode;
      if (valid) _saved = settings;
    });
    // Without valid lines nothing is saved, so Tor never silently connects
    // without the bridges the user asked for.
    if (valid) {
      await (_saving = _saving
          .catchError((Object _) {})
          .then((_) => widget.hub.bridges.save(settings)));
    }
  }

  Future<void> _apply() async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _applying = true);
    try {
      await _saving;
      await widget.hub.applyTorBridges();
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.peerRouteError)));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.hub,
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final colors = Theme.of(context).colorScheme;
      final saved = _saved;
      final problem = _mode == TorBridgeMode.custom ? _problem(strings) : null;
      final changed =
          saved != null &&
          problem == null &&
          widget.hub.torBridgesChanged(saved);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Text(strings.torBridgesHint),
          ),
          if (_loaded && _mode == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Text(
                strings.torBridgesDamaged,
                style: TextStyle(color: colors.error),
              ),
            ),
          if (changed || _applying)
            Card(
              semanticContainer: false,
              color: colors.secondaryContainer,
              child: ListTile(
                title: Text(strings.torBridgesApplyHint),
                trailing: FilledButton(
                  key: const ValueKey('bridges-apply'),
                  onPressed: _applying ? null : _apply,
                  child: Text(strings.networkApply),
                ),
              ),
            ),
          Card(
            semanticContainer: false,
            clipBehavior: Clip.antiAlias,
            child: RadioGroup<TorBridgeMode>(
              groupValue: _mode,
              onChanged: (mode) {
                if (mode != null && _loaded && !_applying) _save(mode);
              },
              child: Column(
                children: [
                  for (final (mode, title, hint) in [
                    (
                      TorBridgeMode.none,
                      strings.torBridgesNone,
                      strings.torBridgesNoneHint,
                    ),
                    (
                      TorBridgeMode.auto,
                      strings.torBridgesAuto,
                      strings.torBridgesAutoHint,
                    ),
                    (TorBridgeMode.obfs4, 'obfs4', strings.torBridgesObfs4Hint),
                    (
                      TorBridgeMode.snowflake,
                      'Snowflake',
                      strings.torBridgesSnowflakeHint,
                    ),
                    (
                      TorBridgeMode.custom,
                      strings.torBridgesCustom,
                      strings.torBridgesCustomHint,
                    ),
                  ])
                    RadioListTile<TorBridgeMode>(
                      key: ValueKey('bridge-${mode.name}'),
                      value: mode,
                      title: Text(title),
                      subtitle: Text(hint),
                    ),
                  if (_mode == TorBridgeMode.custom)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      child: TextField(
                        enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(
                          context,
                        ).enabled,
                        key: const ValueKey('bridge-lines'),
                        controller: _custom,
                        readOnly: _applying,
                        minLines: 3,
                        maxLines: 8,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: strings.torBridgesLines,
                          errorText: problem,
                          errorMaxLines: 3,
                        ),
                        onChanged: (_) => _save(TorBridgeMode.custom),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );
}
