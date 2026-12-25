import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/app_localizations.dart';
import '../../messenger/file_transfer_files.dart';
import '../../network/local_addresses.dart';
import '../invite_links.dart';
import 'backup_file.dart';
import 'backup_page.dart';
import 'move_link.dart';

/// What the old device does with its profile while it moves.
class MoveSource {
  const MoveSource({
    required this.write,
    required this.setOffline,
    required this.switchOff,
    required this.onMoved,
  });

  final WriteBackup write;

  /// Ends the connections before the backup is made, or allows them again.
  final Future<void> Function(bool offline) setOffline;

  /// The profile is not opened here any more from the next start on.
  final Future<void> Function() switchOff;

  /// Everything of the profile is to be closed now.
  final VoidCallback onMoved;
}

enum _Stage { waiting, joining, confirm, preparing, transfer, failed }

/// Moves the profile straight to another device in the same network. The page is
/// open on both; one of them reads the code of the other.
class MovePage extends StatefulWidget {
  const MovePage({
    super.key,
    this.source,
    this.addresses = localAddresses,
    this.folder = getTemporaryDirectory,
    this.open = OpenBackup.open,
  });

  /// Null on the new device; the page then closes with an [OpenBackup].
  final MoveSource? source;
  final Future<List<String>> Function() addresses;
  final Future<Directory> Function() folder;
  final Future<OpenBackup> Function(ChosenFile file, String password) open;

  static Future<OpenBackup?> show(BuildContext context, {MoveSource? source}) =>
      Navigator.push<OpenBackup>(
        context,
        MaterialPageRoute(builder: (_) => MovePage(source: source)),
      );

  @override
  State<MovePage> createState() => _MovePageState();
}

class _MovePageState extends State<MovePage> {
  _Stage _stage = _Stage.waiting;
  MoveHost? _host;
  MoveLink? _link;
  MoveProblem? _problem;
  int _messages = 0;
  double _part = 0;

  /// Counts the attempts: what an earlier one still reports is ignored.
  int _attempt = 0;

  bool get _sends => widget.source != null;
  MoveRole get _role => _sends ? MoveRole.send : MoveRole.receive;

  @override
  void initState() {
    super.initState();
    unawaited(_wait());
  }

  @override
  void dispose() {
    _attempt++;
    _host?.close();
    _link?.close();
    super.dispose();
  }

  void _fail(Object error) {
    _host?.close();
    _link?.close();
    _host = null;
    _link = null;
    if (!mounted) return;
    setState(() {
      _stage = _Stage.failed;
      _problem = error is MoveFailure ? error.problem : MoveProblem.broken;
    });
  }

  /// Shows a code and waits for the other device.
  Future<void> _wait() async {
    final attempt = ++_attempt;
    setState(() {
      _stage = _Stage.waiting;
      _problem = null;
    });
    try {
      final host = await MoveHost.start(_role, await widget.addresses());
      if (!mounted || attempt != _attempt) return host.close();
      setState(() => _host = host);
      final link = await host.link;
      if (!mounted || attempt != _attempt) return link.close();
      await _connected(link);
    } catch (error) {
      if (attempt == _attempt) _fail(error);
    }
  }

  Future<void> _join(String text) async {
    final code = MoveCode.parse(text);
    if (code == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).moveCodeWrong)),
      );
      return;
    }
    final attempt = ++_attempt;
    _host?.close();
    setState(() {
      _host = null;
      _stage = _Stage.joining;
    });
    try {
      final link = await joinMove(code);
      if (!mounted || attempt != _attempt) return link.close();
      await _connected(link);
    } catch (error) {
      if (attempt == _attempt) _fail(error);
    }
  }

  Future<void> _connected(MoveLink link) async {
    link.keepAlive();
    setState(() {
      _host = null;
      _link = link;
      _stage = _Stage.confirm;
    });
    if (!_sends) await _receive(link);
  }

  Future<File> _file() async => File(
    path.join(
      (await widget.folder()).path,
      'move-${DateTime.now().microsecondsSinceEpoch}.2pbackup',
    ),
  );

  void _progress(int done, int total) {
    final part = total == 0 ? 0.0 : done / total;
    if (mounted && (part - _part >= 0.01 || done == total)) {
      setState(() {
        _stage = _Stage.transfer;
        _part = part;
      });
    }
  }

  Future<void> _receive(MoveLink link) async {
    final backup = await link.receiveProfile(
      file: await _file(),
      check: (file, password) => widget.open(
        ChosenFile(file, path.basename(file), temporary: true),
        password,
      ),
      discard: (backup) => backup.close(),
      onBegin: () {
        if (mounted) setState(() => _stage = _Stage.preparing);
      },
      onProgress: _progress,
    );
    if (!mounted) return backup.close();
    Navigator.pop(context, backup..moved = true);
  }

  Future<void> _send() async {
    final link = _link, source = widget.source;
    if (link == null || source == null) return;
    setState(() {
      _stage = _Stage.preparing;
      _messages = 0;
      _part = 0;
    });
    var moved = false;
    try {
      await source.setOffline(true);
      await link.sendProfile(
        file: await _file(),
        write: (target, password) => source.write(target, password, (count) {
          if (mounted) setState(() => _messages = count);
        }),
        switchOff: () async {
          await source.switchOff();
          moved = true;
        },
        onProgress: _progress,
      );
    } catch (error) {
      if (!moved) {
        await source.setOffline(false).catchError((Object _) {});
        _fail(error);
        return;
      }
    }
    link.close();
    // Also closes the settings, which belong to the profile.
    if (mounted) Navigator.popUntil(context, (route) => route.isFirst);
    source.onMoved();
  }

  Future<void> _scan() async {
    try {
      final text = await InviteLinks.instance.scan();
      if (text != null && mounted) await _join(text);
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).moveScanError)),
      );
    }
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (mounted) await _join(text);
  }

  List<Widget> _content(AppLocalizations strings, ThemeData theme) {
    switch (_stage) {
      case _Stage.waiting:
        final code = _host?.code.toString();
        return [
          Text(_sends ? strings.moveSendText : strings.moveReceiveText),
          const SizedBox(height: 12),
          Text(strings.moveNetwork),
          const SizedBox(height: 20),
          Center(
            child: SizedBox.square(
              dimension: 240,
              child: code == null
                  ? const Center(child: CircularProgressIndicator())
                  : QrImageView(
                      key: const ValueKey('move-code'),
                      data: code,
                      backgroundColor: Colors.white,
                      semanticsLabel: strings.moveCode,
                    ),
            ),
          ),
          const SizedBox(height: 20),
          if (InviteLinks.canScan) ...[
            FilledButton.icon(
              key: const ValueKey('move-scan'),
              onPressed: _scan,
              icon: const Icon(Icons.qr_code_scanner_rounded),
              label: Text(strings.moveScan),
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton(
                key: const ValueKey('move-copy'),
                onPressed: code == null
                    ? null
                    : () => Clipboard.setData(ClipboardData(text: code)),
                child: Text(strings.moveCopy),
              ),
              TextButton(
                key: const ValueKey('move-paste'),
                onPressed: _paste,
                child: Text(strings.movePaste),
              ),
            ],
          ),
        ];
      case _Stage.joining:
        return [BackupProgress(text: strings.moveJoining)];
      case _Stage.confirm:
        return [
          Text(
            _sends ? strings.moveConfirmSend : strings.moveConfirmReceive,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          Text(
            _link!.check.replaceFirstMapped(
              RegExp(r'^\d{3}'),
              (half) => '${half[0]} ',
            ),
            key: const ValueKey('move-check'),
            textAlign: TextAlign.center,
            style: theme.textTheme.displaySmall,
          ),
          if (_sends) ...[
            const SizedBox(height: 20),
            FilledButton(
              key: const ValueKey('move-start'),
              onPressed: _send,
              child: Text(strings.moveStart),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(strings.cancel),
            ),
          ],
        ];
      case _Stage.preparing:
        return [
          BackupProgress(
            text: _sends
                ? strings.backupProgress(_messages)
                : strings.movePreparing,
          ),
        ];
      case _Stage.transfer:
        return [
          LinearProgressIndicator(value: _part),
          const SizedBox(height: 16),
          Text(
            strings.moveProgress((_part * 100).floor()),
            textAlign: TextAlign.center,
          ),
        ];
      case _Stage.failed:
        return [
          Text(
            switch (_problem!) {
              MoveProblem.unreachable => strings.moveUnreachable,
              MoveProblem.offline => strings.moveOffline,
              MoveProblem.role => strings.moveSameRole,
              MoveProblem.newer => strings.moveNewer,
              MoveProblem.broken =>
                _sends ? strings.moveBrokenSend : strings.moveBrokenReceive,
            },
            key: const ValueKey('move-problem'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
          const SizedBox(height: 20),
          FilledButton(
            key: const ValueKey('move-retry'),
            onPressed: () => unawaited(_wait()),
            child: Text(strings.retry),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return BackupScaffold(
      title: _sends ? strings.moveSend : strings.moveReceive,
      busy: _stage == _Stage.preparing || _stage == _Stage.transfer,
      children: _content(strings, Theme.of(context)),
    );
  }
}

/// What the old device shows from now on instead of the chats.
class MovedPage extends StatelessWidget {
  const MovedPage({super.key, required this.onErase, required this.onReturn});

  final VoidCallback onErase;

  /// The move did not work out, and the profile is to be used here again.
  final VoidCallback onReturn;

  Future<void> _ask(
    BuildContext context,
    String title,
    String text,
    String action,
    VoidCallback run,
  ) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppLocalizations.of(context).cancel),
          ),
          FilledButton(
            key: const ValueKey('moved-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (sure == true) run();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return BackupScaffold(
      title: strings.movedTitle,
      busy: false,
      children: [
        Text(strings.movedText),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('moved-erase'),
          onPressed: () => _ask(
            context,
            strings.eraseProfile,
            strings.movedEraseText,
            strings.eraseProfileConfirm,
            onErase,
          ),
          child: Text(strings.eraseProfile),
        ),
        const SizedBox(height: 8),
        TextButton(
          key: const ValueKey('moved-return'),
          onPressed: () => _ask(
            context,
            strings.movedReturn,
            strings.movedReturnText,
            strings.movedReturn,
            onReturn,
          ),
          child: Text(strings.movedReturn),
        ),
      ],
    );
  }
}
