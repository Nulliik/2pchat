import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../engine/engine_native.dart';
import '../../keyboard_privacy.dart';
import '../../l10n/app_localizations.dart';
import '../../messenger/file_transfer_files.dart';
import 'backup_file.dart';

/// Writes the backup to the path it is given and returns how many messages were left
/// out.
typedef WriteBackup = Future<int> Function(
  String target,
  String password,
  void Function(int count) onMessages,
);

/// Saves the profile to a file under a password.
class BackupPage extends StatefulWidget {
  const BackupPage({
    super.key,
    required this.write,
    this.save = saveStoredFile,
  });

  final WriteBackup write;
  final Future<bool> Function(
    String name,
    Future<void> Function(String path) export,
  )
  save;

  static Future<void> open(BuildContext context, WriteBackup write) =>
      Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => BackupPage(write: write)),
      );

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  final _password = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  int _messages = 0;
  String? _problem;
  String? _result;

  @override
  void dispose() {
    _password.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final strings = AppLocalizations.of(context);
    final password = _password.text;
    if (password.runes.length < minBackupPassword) {
      setState(() => _problem = strings.backupPasswordShort(minBackupPassword));
      return;
    }
    if (password != _again.text) {
      setState(() => _problem = strings.backupPasswordOther);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _messages = 0;
      _problem = _result = null;
    });
    final day = DateTime.now().toIso8601String().substring(0, 10);
    try {
      var unread = 0;
      final saved = await widget.save('2pchat-$day.2pbackup', (target) async {
        unread = await widget.write(target, password, (count) {
          if (mounted) setState(() => _messages = count);
        });
      });
      if (!mounted) return;
      setState(() {
        if (!saved) return;
        _password.clear();
        _again.clear();
        _result = unread == 0
            ? strings.backupSaved
            : '${strings.backupSaved} ${strings.backupUnread(unread)}';
      });
    } catch (_) {
      if (mounted) setState(() => _problem = strings.backupError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return BackupScaffold(
      title: strings.backup,
      busy: _busy,
      children: [
        Text(strings.backupText),
        const SizedBox(height: 12),
        Text(strings.backupOneDevice),
        const SizedBox(height: 20),
        _PasswordField(
          key: const ValueKey('backup-password'),
          controller: _password,
          label: strings.backupPassword,
          enabled: !_busy,
        ),
        const SizedBox(height: 12),
        _PasswordField(
          key: const ValueKey('backup-password-again'),
          controller: _again,
          label: strings.backupPasswordAgain,
          enabled: !_busy,
          onSubmitted: _save,
        ),
        const SizedBox(height: 8),
        Text(
          strings.backupPasswordHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        _Outcome(problem: _problem, result: _result),
        const SizedBox(height: 20),
        if (_busy)
          BackupProgress(text: strings.backupProgress(_messages))
        else
          FilledButton.icon(
            key: const ValueKey('backup-save'),
            onPressed: _save,
            icon: const Icon(Icons.save_alt_rounded),
            label: Text(strings.backupSave),
          ),
      ],
    );
  }
}

/// Chooses a backup and opens it; closes with an [OpenBackup] or null.
class RestorePage extends StatefulWidget {
  const RestorePage({
    super.key,
    this.choose = chooseBackup,
    this.open = OpenBackup.open,
  });

  final Future<ChosenFile?> Function() choose;
  final Future<OpenBackup> Function(ChosenFile file, String password) open;

  static Future<OpenBackup?> show(BuildContext context) =>
      Navigator.push<OpenBackup>(
        context,
        MaterialPageRoute(builder: (_) => const RestorePage()),
      );

  @override
  State<RestorePage> createState() => _RestorePageState();
}

class _RestorePageState extends State<RestorePage> {
  final _password = TextEditingController();
  ChosenFile? _file;
  bool _busy = false;
  bool _opened = false;
  String? _problem;

  @override
  void dispose() {
    _password.dispose();
    // An opened backup needs the file and removes the copy itself.
    if (!_opened) unawaited(_file?.discard());
    super.dispose();
  }

  Future<void> _choose() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final file = await widget.choose();
      if (file == null) return;
      if (!mounted) return await file.discard();
      unawaited(_file?.discard());
      _file = file;
    } catch (_) {
      if (mounted) _problem = AppLocalizations.of(context).restoreError;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() async {
    final strings = AppLocalizations.of(context);
    final file = _file;
    if (file == null || _password.text.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final backup = await widget.open(file, _password.text);
      _opened = true;
      if (!mounted) return await backup.close();
      Navigator.pop(context, backup);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _problem = error is EngineFailure && error.code == 'backupPassword'
            ? strings.restorePasswordWrong
            : strings.restoreError;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return BackupScaffold(
      title: strings.restoreTitle,
      busy: _busy,
      children: [
        Text(strings.restoreText),
        const SizedBox(height: 12),
        Text(strings.backupOneDevice),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          key: const ValueKey('restore-choose'),
          onPressed: _busy ? null : _choose,
          icon: const Icon(Icons.folder_open_rounded),
          label: Text(
            _file?.name ?? strings.restoreChoose,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (_file == null) _Outcome(problem: _problem),
        if (_file != null) ...[
          const SizedBox(height: 16),
          _PasswordField(
            key: const ValueKey('restore-password'),
            controller: _password,
            label: strings.backupPassword,
            enabled: !_busy,
            onSubmitted: _open,
          ),
          _Outcome(problem: _problem),
          const SizedBox(height: 20),
          if (_busy)
            const BackupProgress()
          else
            FilledButton(
              key: const ValueKey('restore-open'),
              onPressed: _open,
              child: Text(strings.restoreStart),
            ),
        ],
      ],
    );
  }
}

class BackupProgress extends StatelessWidget {
  const BackupProgress({super.key, this.text});

  final String? text;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const CircularProgressIndicator(),
      if (text case final text?) ...[
        const SizedBox(height: 16),
        Text(text, textAlign: TextAlign.center),
      ],
    ],
  );
}

class BackupScaffold extends StatelessWidget {
  const BackupScaffold({
    super.key,
    required this.title,
    required this.busy,
    required this.children,
  });

  final String title;
  final bool busy;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(title: Text(title), automaticallyImplyLeading: !busy),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: children,
            ),
          ),
        ),
      ),
    ),
  );
}

class _Outcome extends StatelessWidget {
  const _Outcome({this.problem, this.result});

  final String? problem;
  final String? result;

  @override
  Widget build(BuildContext context) {
    final text = problem ?? result;
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          key: const ValueKey('backup-outcome'),
          style: problem == null
              ? null
              : TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ),
    );
  }
}

class _PasswordField extends StatefulWidget {
  const _PasswordField({
    super.key,
    required this.controller,
    required this.label,
    required this.enabled,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final VoidCallback? onSubmitted;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    enabled: widget.enabled,
    obscureText: _hidden,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context).enabled,
    decoration: InputDecoration(
      labelText: widget.label,
      suffixIcon: IconButton(
        onPressed: () => setState(() => _hidden = !_hidden),
        icon: Icon(
          _hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
        ),
      ),
    ),
    onSubmitted: (_) => widget.onSubmitted?.call(),
  );
}
