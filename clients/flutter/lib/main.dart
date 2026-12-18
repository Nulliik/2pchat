import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'chat/chat_store.dart';
import 'chat/chat_workspace.dart';
import 'chat/sqlite_chat_store.dart';
import 'engine/engine_startup_error.dart';
import 'l10n/app_localizations.dart';
import 'lock/app_lock.dart';
import 'lock/lock_screen.dart';
import 'keyboard_privacy.dart';
import 'messenger/file_transfer_files.dart';
import 'messenger/message_notifier.dart';
import 'messenger/messenger_hub.dart';
import 'onboarding/onboarding_page.dart';
import 'profile/erase_profile.dart';
import 'profile/preview_profile.dart';
import 'theme/twopchat_theme.dart';
import 'update/update_service.dart';

Locale resolveAppLocale({
  required Locale? preference,
  required List<Locale> platformLocales,
}) {
  const fallback = Locale('en');
  final selected = preference ?? platformLocales.firstOrNull;
  if (selected == null ||
      !AppLocalizations.supportedLocales.any(
        (locale) => locale.languageCode == selected.languageCode,
      )) {
    return fallback;
  }
  return basicLocaleListResolution([
    selected,
  ], AppLocalizations.supportedLocales);
}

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
  const TwopchatApp({
    super.key,
    this.openStore = _openStore,
    this.profile,
    this.introduce = true,
  });

  final Future<ChatStore> Function() openStore;
  final PreviewProfile? profile;

  /// Whether a new profile is introduced first. Tests of other screens skip it.
  final bool introduce;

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
  bool _incognitoKeyboard = false;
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
        _incognitoKeyboard = data['incognitoKeyboard'] == true;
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
          'incognitoKeyboard': _incognitoKeyboard,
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

  Locale get _activeLocale => resolveAppLocale(
    preference: _locale,
    platformLocales: WidgetsBinding.instance.platformDispatcher.locales,
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '2PChat',
    debugShowCheckedModeBanner: false,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    locale: _activeLocale,
    themeMode: _themeMode,
    theme: twopchatTheme(Brightness.light, accent: _accent),
    darkTheme: twopchatTheme(Brightness.dark, accent: _accent, amoled: _amoled),
    builder: (context, child) {
      final media = MediaQuery.of(context);
      final content = _lock == null
          ? child!
          : LockGate(lock: _lock!, child: child!);
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: twopchatSystemOverlayStyle(Theme.of(context).brightness),
        child: KeyboardPrivacyScope(
          enabled: _incognitoKeyboard,
          supported: Platform.isAndroid,
          onChanged: (value) => setState(() {
            _incognitoKeyboard = value;
            unawaited(_savePreferences());
          }),
          child: MediaQuery(
            data: media.copyWith(
              disableAnimations: media.disableAnimations || _reduceMotion,
            ),
            child: content,
          ),
        ),
      );
    },
    home: _OpenWorkspace(
      openStore: widget.openStore,
      profile: widget.profile,
      introduce: widget.introduce,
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
      locale: _activeLocale,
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
    required this.introduce,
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
  final bool introduce;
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
  String? hubFailureCode,
  bool introduce,
});

class _OpenWorkspaceState extends State<_OpenWorkspace> {
  late Future<_Opened> _opening;
  // The introduction ended in this run; an erased profile is introduced again.
  bool _introduced = false;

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
      return (
        store: store,
        hub: null,
        notifier: null,
        hubFailed: false,
        hubFailureCode: null,
        introduce: false,
      );
    }
    return _openWithNetworkFallback(store, profile);
  }

  Future<_Opened> _openWithNetworkFallback(
    ChatStore store,
    PreviewProfile profile,
  ) async {
    MessengerHub? hub;
    MessageNotifier? notifier;
    try {
      hub = await MessengerHub.open(profile);
      notifier = await MessageNotifier.start(hub);
      unawaited(hub.updates.start());
      final needsIntroduction =
          widget.introduce &&
          await OnboardingPage.needed(profile).catchError((Object _) => true);
      final needsProfile = hub.ownProfile.name.trim().isEmpty;
      return (
        store: store,
        hub: hub,
        notifier: notifier,
        hubFailed: false,
        hubFailureCode: null,
        introduce: needsIntroduction || needsProfile,
      );
    } catch (error) {
      notifier?.close();
      try {
        await hub?.close();
      } catch (_) {
        // Keep the local chat workspace available after a network startup error.
      }
      final code = engineFailureCode(error);
      debugPrint('2PChat network engine failed: $code');
      return (
        store: store,
        hub: null,
        notifier: null,
        hubFailed: true,
        hubFailureCode: code,
        introduce: true,
      );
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
      _introduced = false;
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
        if (opened.hubFailed) {
          final strings = AppLocalizations.of(context);
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(strings.engineError, textAlign: TextAlign.center),
                    if (opened.hubFailureCode case final code?) ...[
                      const SizedBox(height: 8),
                      SelectableText(strings.engineFailureCode(code)),
                    ],
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => setState(() => _opening = _open()),
                      child: Text(strings.retry),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        if (opened.hub case final hub? when opened.introduce && !_introduced) {
          return OnboardingPage(
            hub: hub,
            onDone: () => setState(() => _introduced = true),
          );
        }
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
