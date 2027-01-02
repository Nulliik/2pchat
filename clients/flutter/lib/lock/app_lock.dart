import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_native.dart';
import '../media/media_controller.dart';
import '../media/picture_sizes.dart';
import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';

enum UnlockResult { opened, wrong, wait, erase }

/// The code that opens the screen. It keeps people who hold the unlocked
/// device out of the application; the data itself is sealed by the system, so
/// this is a door and not a key. Messages arrive while it is closed.
class AppLock extends ChangeNotifier with WidgetsBindingObserver {
  AppLock(this._profile, {this.hash = _hash, this.now = DateTime.now}) {
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  static const minCode = 4;
  static const maxCode = 64;

  /// Minutes until the screen locks by itself; zero is at once when hidden.
  static const delays = [0, 1, 5, 15, 60];
  static const _freeTries = 5;
  static const _maxWait = Duration(hours: 1);

  final PreviewProfile _profile;

  /// Slow on purpose; a guess costs as much as an unlock.
  final Future<Uint8List> Function(String code, Uint8List salt) hash;
  final DateTime Function() now;

  VoidCallback? onLock;

  /// Erases the profile, for the code given under threat.
  Future<void> Function()? onErase;

  bool _loaded = false;
  bool _locked = false;
  bool _busy = false;
  Uint8List? _salt;
  Uint8List? _code;
  Uint8List? _eraseCode;
  bool? _numericCode;
  int? _codeLength;
  bool? _eraseNumericCode;
  int? _eraseCodeLength;
  int _minutes = 1;
  int _tries = 0;
  DateTime? _until;
  DateTime _used = DateTime.now();
  Timer? _idle;

  bool get enabled => _code != null;
  bool get hasEraseCode => _eraseCode != null;
  bool? get numericCode => _numericCode;
  int? get codeLength => _codeLength;
  bool? get eraseNumericCode => _eraseNumericCode;
  int? get eraseCodeLength => _eraseCodeLength;
  bool get usesNumericPad => _numericCode == true;
  int get minutes => _minutes;

  /// Whether the content must not be shown.
  bool get closed => !_loaded || _locked;
  bool get loaded => _loaded;

  /// How long no code is accepted.
  Duration get wait {
    final until = _until;
    if (until == null) return Duration.zero;
    final left = until.difference(now());
    // A clock that was set back must not lock for longer than the limit.
    if (left > _maxWait) return _maxWait;
    return left.isNegative ? Duration.zero : left;
  }

  Future<SealedText> _file() async => SealedText(
    File(path.join((await _profile.directory()).path, 'app-lock')),
    'app-lock',
  );

  /// Reads the state again; a set code locks.
  Future<void> load() async {
    _salt = _code = _eraseCode = null;
    _numericCode = null;
    _codeLength = null;
    _eraseNumericCode = null;
    _eraseCodeLength = null;
    _tries = 0;
    _until = null;
    try {
      final text = await (await _file()).load();
      if (text != null) {
        final value = jsonDecode(text) as Map;
        final erase = value['erase'] as String?;
        final until = value['until'] as int?;
        final code = base64Decode(value['code'] as String);
        _salt = base64Decode(value['salt'] as String);
        _eraseCode = erase == null ? null : base64Decode(erase);
        _minutes = value['minutes'] as int;
        _tries = value['tries'] as int;
        _numericCode = value['numeric'] as bool?;
        _codeLength = value['length'] as int?;
        _eraseNumericCode = value['eraseNumeric'] as bool?;
        _eraseCodeLength = value['eraseLength'] as int?;
        _until = until == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(until);
        _code = code;
      }
    } catch (_) {
      // Whoever can damage the file can also remove it.
    }
    _loaded = true;
    _locked = enabled;
    if (_locked) onLock?.call();
    await _watch();
    notifyListeners();
  }

  Future<void> _save() async {
    final file = await _file();
    final code = _code;
    if (code == null) return file.delete();
    await file.save(
      jsonEncode({
        'salt': base64Encode(_salt!),
        'code': base64Encode(code),
        if (_eraseCode case final erase?) 'erase': base64Encode(erase),
        'minutes': _minutes,
        'tries': _tries,
        'numeric': ?_numericCode,
        'length': ?_codeLength,
        'eraseNumeric': ?_eraseNumericCode,
        'eraseLength': ?_eraseCodeLength,
        if (_until case final until?) 'until': until.millisecondsSinceEpoch,
      }),
    );
  }

  /// Checks a code and opens the screen if it is right.
  Future<UnlockResult> unlock(String code) async {
    final result = await _check(code);
    if (result == UnlockResult.opened) {
      if (_numericCode == null) {
        _numericCode = _digitsOnly(code);
        _codeLength = _numericCode! ? code.length : null;
        try {
          await _save();
        } catch (_) {
          // Keep unlocking if the optional input-mode hint cannot be saved.
          _numericCode = null;
          _codeLength = null;
        }
      }
      _locked = false;
      touch();
      notifyListeners();
    } else if (result == UnlockResult.erase) {
      try {
        await onErase?.call();
      } finally {
        await load();
      }
    }
    return result;
  }

  /// Whether [code] is the code, for changing the settings. The code that
  /// erases is an ordinary wrong one here.
  Future<bool> confirm(String code) async =>
      await _check(code, erasing: false) == UnlockResult.opened;

  Future<UnlockResult> _check(String code, {bool erasing = true}) async {
    if (_busy || !enabled || wait > Duration.zero) return UnlockResult.wait;
    _busy = true;
    try {
      // Counted before the answer is known, so ending the process is no way
      // to guess for free.
      _tries++;
      if (_tries >= _freeTries) {
        final seconds = 30 * math.pow(2, math.min(_tries - _freeTries, 7));
        _until = now().add(Duration(seconds: seconds.toInt()));
      }
      await _save();
      final given = _valid(code) ? await hash(code, _salt!) : Uint8List(0);
      final right = _equal(given, _code!);
      final erase = erasing && _eraseCode != null && _equal(given, _eraseCode!);
      if (right) {
        _tries = 0;
        _until = null;
        await _save();
      }
      return right
          ? UnlockResult.opened
          : erase
          ? UnlockResult.erase
          : UnlockResult.wrong;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  static bool _valid(String code) =>
      code.length >= minCode && code.length <= maxCode;

  static bool _digitsOnly(String code) => RegExp(r'^[0-9]+$').hasMatch(code);

  static bool _equal(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }

  /// Sets the code. The code that erases is set again afterwards.
  Future<void> setCode(String code) async {
    if (!_valid(code)) throw ArgumentError('code');
    final random = math.Random.secure();
    final salt = Uint8List.fromList(
      List.generate(16, (_) => random.nextInt(256)),
    );
    final value = await hash(code, salt);
    _salt = salt;
    _code = value;
    _eraseCode = null;
    _numericCode = _digitsOnly(code);
    _codeLength = _numericCode! ? code.length : null;
    _eraseNumericCode = null;
    _eraseCodeLength = null;
    _tries = 0;
    _until = null;
    await _save();
    await _watch();
    notifyListeners();
  }

  /// Sets the code that erases the profile; false if it is the usual one.
  Future<bool> setEraseCode(String? code) async {
    if (code == null) {
      _eraseCode = null;
      _eraseNumericCode = null;
      _eraseCodeLength = null;
    } else {
      if (!_valid(code)) throw ArgumentError('code');
      final value = await hash(code, _salt!);
      if (_equal(value, _code!)) return false;
      _eraseCode = value;
      _eraseNumericCode = _digitsOnly(code);
      _eraseCodeLength = _eraseNumericCode! ? code.length : null;
    }
    await _save();
    notifyListeners();
    return true;
  }

  Future<void> setMinutes(int minutes) async {
    _minutes = minutes;
    touch();
    await _save();
    notifyListeners();
  }

  Future<void> disable() async {
    _salt = _code = _eraseCode = null;
    _numericCode = null;
    _codeLength = null;
    _eraseNumericCode = null;
    _eraseCodeLength = null;
    _locked = false;
    await _save();
    await _watch();
    notifyListeners();
  }

  void lock() {
    if (!enabled || _locked) return;
    _locked = true;
    onLock?.call();
    ActiveMedia.stopAll();
    ShownPictures.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    notifyListeners();
  }

  /// The user did something.
  void touch() => _used = now();

  bool _onKey(KeyEvent event) {
    touch();
    return false;
  }

  Future<void> _watch() async {
    _idle?.cancel();
    touch();
    if (enabled) {
      _idle = Timer.periodic(const Duration(seconds: 5), (_) => checkIdle());
    }
    if (Platform.isAndroid) {
      try {
        // Keeps the content out of screenshots and the list of applications.
        await _android.invokeMethod<void>('secure', {'enabled': enabled});
      } on PlatformException {
        // The lock itself still works.
      }
    }
  }

  static const _android = MethodChannel('2pchat/engine');

  /// Locks if nothing happened for the chosen time.
  void checkIdle() {
    if (!enabled || _minutes == 0) return;
    final idle = now().difference(_used);
    // A clock that was set back counts as long ago.
    if (idle.isNegative || idle >= Duration(minutes: _minutes)) lock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        if (_minutes == 0) lock();
      case AppLifecycleState.resumed:
        checkIdle();
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  /// The back button does nothing to the hidden screens.
  @override
  Future<bool> didPopRoute() async => closed;

  @override
  void dispose() {
    _idle?.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  static Future<Uint8List> _hash(String code, Uint8List salt) async {
    final commands = await EngineCommands.start();
    try {
      final reply = await commands.call({
        'command': 'hashCode',
        'text': code,
        'data': base64Encode(salt),
      });
      return engineBytes(reply['data']);
    } finally {
      commands.stop();
    }
  }
}
