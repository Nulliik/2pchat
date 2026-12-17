import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../engine/engine_service.dart';
import '../messenger/messenger_hub.dart';
import '../network/network_settings.dart';
import '../peer/peer_routes.dart';
import '../profile/sealed_text.dart';

/// The version of this application, as pubspec.yaml has it.
const appVersion = '0.1.0';

/// What the application was started with; it is started so again.
List<String> startArguments = const [];

/// A verified newer version.
@immutable
class AppUpdate {
  AppUpdate(Map<String, Object?> json)
    : version = json['version'] as String,
      notes = json['notes'] as String? ?? '',
      page = json['page'] as String,
      size = ((json['file'] as Map)['size'] as num).toInt();

  final String version;
  final String notes;
  final String page;
  final int size;
}

enum UpdateStage { idle, checking, downloading, installing }

/// route: the chosen routes leave no way now; folder: the folder of the
/// application cannot be written.
enum UpdateProblem { route, signature, folder, failed }

/// Looks for new versions, and installs one when the user says so.
class UpdateService extends ChangeNotifier {
  UpdateService(this.hub);

  static const _android = MethodChannel('2pchat/engine');
  static const _every = Duration(days: 1);

  final MessengerHub hub;
  Timer? _timer;
  Timer? _progress;
  DateTime _checked = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closed = false;

  /// False in a build that could not tell a genuine version from another one.
  bool supported = false;

  /// Looks once a day without being asked.
  bool automatic = true;
  UpdateStage stage = UpdateStage.idle;
  UpdateProblem? problem;
  AppUpdate? found;

  /// The last check found nothing.
  bool upToDate = false;
  int done = 0;

  static String? get platform => switch (Abi.current()) {
    Abi.windowsX64 => 'windows-x64',
    Abi.androidArm64 => 'android-arm64-v8a',
    Abi.androidArm => 'android-armeabi-v7a',
    Abi.androidX64 => 'android-x86_64',
    _ => null,
  };

  Future<SealedText> get _file async => SealedText(
    File(path.join((await hub.profile.directory()).path, 'updates')),
    'updates',
  );

  Future<void> load() async {
    final text = await (await _file).load();
    if (text == null) return;
    try {
      final value = jsonDecode(text) as Map;
      automatic = value['automatic'] as bool;
      _checked = DateTime.fromMillisecondsSinceEpoch(value['checked'] as int);
    } catch (_) {
      // The defaults.
    }
  }

  Future<void> _save() async => (await _file).save(
    jsonEncode({
      'automatic': automatic,
      'checked': _checked.millisecondsSinceEpoch,
    }),
  );

  /// Begins to look from time to time.
  Future<void> start() async {
    try {
      supported = platform != null && await hub.engine.updateReady;
    } on EngineFailure {
      return; // It closes.
    }
    if (!supported) return;
    await load();
    if (_closed) return;
    // Routes need a moment, and a new version is no hurry.
    _timer = Timer(const Duration(minutes: 1), () {
      _due();
      _timer = Timer.periodic(const Duration(hours: 1), (_) => _due());
    });
    unawaited(_clean().catchError((Object _) {}));
  }

  void _due() {
    final since = DateTime.now().difference(_checked);
    if (!automatic || stage != UpdateStage.idle) return;
    // A clock that was set back must not stop it.
    if (since < _every && !since.isNegative) return;
    unawaited(check(asked: false));
  }

  Future<void> setAutomatic(bool on) async {
    automatic = on;
    _notify();
    await _save();
  }

  /// The internet address must not be shown to the place of publication either.
  bool get _hidden =>
      !hub.network.mode.allows(PeerRoute.direct) ||
      hub.network.addressPolicy == AddressPolicy.never;

  Future<void> check({bool asked = true}) async {
    final platform = UpdateService.platform;
    if (stage != UpdateStage.idle || platform == null || !supported) return;
    stage = UpdateStage.checking;
    problem = null;
    upToDate = false;
    if (asked) _notify();
    try {
      found = await hub.engine.checkUpdate(appVersion, platform, tor: _hidden);
      upToDate = found == null;
      _checked = DateTime.now();
      await _save().catchError((Object _) {});
    } on EngineFailure catch (failure) {
      if (asked) problem = _problem(failure);
    } finally {
      stage = UpdateStage.idle;
      _notify();
    }
  }

  static UpdateProblem _problem(EngineFailure failure) =>
      switch (failure.code) {
        'route' => UpdateProblem.route,
        'updateSignature' => UpdateProblem.signature,
        _ => UpdateProblem.failed,
      };

  static Future<Directory> folder() async => Directory(
    Platform.isWindows
        ? path.join(Platform.environment['LOCALAPPDATA']!, '2PChat', 'Updates')
        : path.join((await getTemporaryDirectory()).path, 'updates'),
  );

  /// Removes what an installed version left.
  Future<void> _clean() async {
    final folder = await UpdateService.folder();
    if (stage == UpdateStage.idle && await folder.exists()) {
      await folder.delete(recursive: true);
    }
  }

  /// Fetches and installs the version that was found. On Windows the application
  /// ends and starts again; on Android the release page opens in the browser so
  /// the system installer, not this application, handles the package.
  Future<void> install() async {
    final update = found;
    if (update == null || stage != UpdateStage.idle) return;
    if (Platform.isAndroid) {
      problem = null;
      stage = UpdateStage.installing;
      _notify();
      try {
        final opened = await _android.invokeMethod<bool>('openUpdatePage', {
          'page': update.page,
        });
        if (opened != true) problem = UpdateProblem.failed;
      } catch (_) {
        problem = UpdateProblem.failed;
      } finally {
        stage = UpdateStage.idle;
        _notify();
      }
      return;
    }
    stage = UpdateStage.downloading;
    problem = null;
    done = 0;
    _notify();
    _progress = Timer.periodic(const Duration(milliseconds: 400), (_) async {
      try {
        done = await hub.engine.updateProgress();
        _notify();
      } on EngineFailure {
        // It closes.
      }
    });
    try {
      if (Platform.isWindows && !await _writable(_program.parent)) {
        problem = UpdateProblem.folder;
        return;
      }
      final folder = await UpdateService.folder();
      final file = await hub.engine.downloadUpdate(folder.path, tor: _hidden);
      _progress?.cancel();
      stage = UpdateStage.installing;
      _notify();
      await _installWindows(
        file,
        Directory(path.join(folder.path, update.version)),
      );
    } on EngineFailure catch (failure) {
      problem = _problem(failure);
    } catch (_) {
      problem = UpdateProblem.failed;
    } finally {
      _progress?.cancel();
      stage = UpdateStage.idle;
      _notify();
    }
  }

  Future<void> cancel() => hub.engine.cancelUpdate();

  static File get _program => File(Platform.resolvedExecutable);

  static Future<bool> _writable(Directory folder) async {
    final probe = File(path.join(folder.path, '.update-$pid'));
    try {
      await probe.writeAsString('');
      await probe.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> _installWindows(String package, Directory unpacked) async {
    await hub.engine.unpackUpdate(package, unpacked.path);
    await Process.start(
      path.join(unpacked.path, '2pchat_update.exe'),
      ['-pid', '$pid', '-to', _program.parent.path, '--', ...startArguments],
      workingDirectory: unpacked.path,
      mode: ProcessStartMode.detached,
    );
    // It waits for the end of this process.
    await hub.close().timeout(const Duration(seconds: 15), onTimeout: () {});
    exit(0);
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _progress?.cancel();
  }
}
