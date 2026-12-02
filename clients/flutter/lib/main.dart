import 'dart:async';
import 'dart:convert';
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
  ThemeMode _themeMode = ThemeMode.system;
  TwopchatAccent _accent = TwopchatAccent.mint;
  bool _amoled = false;
  bool _reduceMotion = false;
  Locale? _locale;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPreferences());
    _initLock();
  }

  Future<File> _preferencesFile() async {
    final directory = await (widget.profile ?? const PreviewProfile())
        .directory();
    return File(path.join(directory.path, 'ui_preferences.json'));
  }

  Future<void> _loadPreferences() async {
    try {
      final file = await _preferencesFile();
      if (!await file.exists()) return;
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _themeMode = ThemeMode.values.firstWhere(
          (v) => v.name == data['themeMode'],
          orElse: () => ThemeMode.system,
        );
        _accent = TwopchatAccent.values.firstWhere(
          (v) => v.name == data['accent'],
          orElse: () => TwopchatAccent.mint,
        );
        _amoled = data['amoled'] == true;
        _reduceMotion = data['reduceMotion'] == true;
        final language = data['language'] as String?;
        _locale = language == null ? null : Locale(language);
      });
    } catch (_) {}
  }

  Future<void> _savePreferences() async {
    try {
      final file = await _preferencesFile();
      await file.writeAsString(
        jsonEncode({
          'themeMode': _themeMode.name,
          'accent': _accent.name,
          'amoled': _amoled,
          'reduceMotion': _reduceMotion,
          'language': _locale?.languageCode,
        }),
      );
    } catch (_) {}
  }

  void _initLock() {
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
    locale: _locale,
    themeMode: _themeMode,
    theme: twopchatTheme(Brightness.light, accent: _accent),
    darkTheme: twopchatTheme(Brightness.dark, accent: _accent, amoled: _amoled),
    builder: (context, child) =>
        _lock == null ? child! : LockGate(lock: _lock!, child: child!),
    home: _OpenWorkspace(
      openStore: widget.openStore,
      profile: widget.profile,
      lock: _lock,
      accent: _accent,
      onAccentChanged: (value) => setState(() {
        _accent = value;
        unawaited(_savePreferences());
      }),
      themeMode: _themeMode,
      onThemeModeChanged: (value) => setState(() {
        _themeMode = value;
        unawaited(_savePreferences());
      }),
      amoled: _amoled,
      onAmoledChanged: (value) => setState(() {
        _amoled = value;
        unawaited(_savePreferences());
      }),
      locale: _locale ?? const Locale('en'),
      onLocaleChanged: (value) => setState(() {
        _locale = value;
        unawaited(_savePreferences());
      }),
      reduceMotion: _reduceMotion,
      onReduceMotionChanged: (value) => setState(() {
        _reduceMotion = value;
        unawaited(_savePreferences());
      }),
    ),
  );
}

class _OpenWorkspace extends StatefulWidget {
  const _OpenWorkspace({
    required this.openStore,
    required this.profile,
    required this.lock,
    required this.accent,
    required this.onAccentChanged,
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.amoled,
    required this.onAmoledChanged,
    required this.locale,
    required this.onLocaleChanged,
    required this.reduceMotion,
    required this.onReduceMotionChanged,
  });

  final Future<ChatStore> Function() openStore;
  final PreviewProfile? profile;
  final AppLock? lock;
  final TwopchatAccent accent;
  final ValueChanged<TwopchatAccent> onAccentChanged;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final bool amoled;
  final ValueChanged<bool> onAmoledChanged;
  final Locale locale;
  final ValueChanged<Locale> onLocaleChanged;
  final bool reduceMotion;
  final ValueChanged<bool> onReduceMotionChanged;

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
    unawaited(_opening.then(_close).catchError((Object _) {}));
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
          accent: widget.accent,
          onAccentChanged: widget.onAccentChanged,
          themeMode: widget.themeMode,
          onThemeModeChanged: widget.onThemeModeChanged,
          amoled: widget.amoled,
          onAmoledChanged: widget.onAmoledChanged,
          locale: widget.locale,
          onLocaleChanged: widget.onLocaleChanged,
          reduceMotion: widget.reduceMotion,
          onReduceMotionChanged: widget.onReduceMotionChanged,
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
