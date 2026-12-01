import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'chat/chat_store.dart';
import 'chat/chat_workspace.dart';
import 'chat/sqlite_chat_store.dart';
import 'l10n/app_localizations.dart';
import 'lock/app_lock.dart';
import 'lock/lock_screen.dart';
import 'messenger/file_transfer_files.dart';
import 'messenger/message_notifier.dart';
import 'messenger/messenger_hub.dart';
import 'profile/erase_profile.dart';
import 'profile/preview_profile.dart';
import 'theme/twopchat_theme.dart';
import 'update/update_service.dart';

void main(List<String> args) {
  final option = args.where((arg) => arg.startsWith('--profile=')).firstOrNull;
  final profile = PreviewProfile(
    name: Platform.isWindows ? option?.substring('--profile='.length) : null,
  );
  startArguments = args;
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(removeOldCopies());
  runApp(
    TwopchatApp(
      profile: profile,
      openStore: () => TwopchatApp._openStore(profile: profile),
    ),
  );
}

class TwopchatApp extends StatefulWidget {
  const TwopchatApp({super.key, this.openStore = _openStore, this.profile});

  final Future<ChatStore> Function() openStore;
  final PreviewProfile? profile;

  static Future<ChatStore> _openStore({
    PreviewProfile profile = const PreviewProfile(),
  }) async {
    final directory = await profile.directory();
    return SqliteChatStore.open(
      path.join(directory.path, 'local_chats.sqlite3'),
    );
  }

  @override
  State<TwopchatApp> createState() => _TwopchatAppState();
}

class _TwopchatAppState extends State<TwopchatApp> {
  AppLock? _lock;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile;
    if (profile == null || !(Platform.isWindows || Platform.isAndroid)) return;
    final lock = _lock = AppLock(profile);
    unawaited(lock.load());
  }

  @override
  void dispose() {
    _lock?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '2PChat',
    debugShowCheckedModeBanner: false,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    theme: twopchatTheme(Brightness.light),
    darkTheme: twopchatTheme(Brightness.dark),
    builder: (context, child) => _lock == null
        ? child!
        : LockGate(lock: _lock!, child: child!),
    home: _OpenWorkspace(
      openStore: widget.openStore,
      profile: widget.profile,
      lock: _lock,
    ),
  );
}

class _OpenWorkspace extends StatefulWidget {
  const _OpenWorkspace({
    required this.openStore,
    required this.profile,
    required this.lock,
  });

  final Future<ChatStore> Function() openStore;
  final PreviewProfile? profile;
  final AppLock? lock;

  @override
  State<_OpenWorkspace> createState() => _OpenWorkspaceState();
}

typedef _Opened = ({
  ChatStore store,
  MessengerHub? hub,
  MessageNotifier? notifier,
  bool hubFailed,
});

class _OpenWorkspaceState extends State<_OpenWorkspace> {
  late Future<_Opened> _opening;

  @override
  void initState() {
    super.initState();
    _opening = _open();
    widget.lock?.onErase = _eraseAll;
  }

  /// Local chats open first; the network engine is optional so a failure there
  /// never hides local history.
  Future<_Opened> _open() async {
    final store = await widget.openStore();
    final profile = widget.profile;
    if (profile == null || !(Platform.isWindows || Platform.isAndroid)) {
      return (store: store, hub: null, notifier: null, hubFailed: false);
    }
    try {
      final hub = await MessengerHub.open(profile);
      final notifier = await MessageNotifier.start(hub);
      unawaited(hub.updates.start());
      return (store: store, hub: hub, notifier: notifier, hubFailed: false);
    } catch (_) {
      return (store: store, hub: null, notifier: null, hubFailed: true);
    }
  }

  void _erase() => unawaited(_eraseAll().catchError((Object _) {}));

  Future<void> _eraseAll() {
    final profile = widget.profile!;
    final opened = _opening;
    Future<_Opened> reopen() async {
      try {
        final previous = await opened;
        // The screens that use these are gone after this frame.
        await WidgetsBinding.instance.endOfFrame;
        await _close(previous);
      } catch (_) {
        // What did not open or close is erased all the same.
      }
      await eraseProfile(profile);
      await widget.lock?.load();
      return _open();
    }

    final next = reopen();
    setState(() {
      _opening = next;
    });
    return next;
  }

  static Future<void> _close(_Opened opened) async {
    opened.notifier?.close();
    await opened.hub?.close();
    await opened.store.close();
  }

  @override
  void dispose() {
    unawaited(
      _opening
          .then(_close)
          .catchError((Object _) {}),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Opened>(
    future: _opening,
    builder: (context, snapshot) {
      // The previous value stays in the snapshot while a new one is awaited.
      if (snapshot.data case final opened?
          when snapshot.connectionState == ConnectionState.done) {
        return ChatWorkspace(
          store: opened.store,
          profile: widget.profile,
          hub: opened.hub,
          notifications: opened.notifier?.settings,
          hubFailed: opened.hubFailed,
          onErase: widget.profile == null ? null : _erase,
          lock: widget.lock,
        );
      }
      final strings = AppLocalizations.of(context);
      return Scaffold(
        body: Center(
          child:
              snapshot.hasError &&
                  snapshot.connectionState == ConnectionState.done
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(strings.storageError),
                    TextButton(
                      onPressed: () => setState(() => _opening = _open()),
                      child: Text(strings.retry),
                    ),
                  ],
                )
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}
