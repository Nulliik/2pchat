import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_service.dart';
import '../peer/peer_routes.dart';
import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';

/// What traffic was for; the names are the engine's.
enum TrafficKind { messages, photos, videos, gifs, stickers, voice, files, service }

/// Bytes and whole things, sent and received.
@immutable
class TrafficCount {
  const TrafficCount({
    this.sent = 0,
    this.received = 0,
    this.sentItems = 0,
    this.receivedItems = 0,
  });

  final int sent;
  final int received;
  final int sentItems;
  final int receivedItems;

  int get bytes => sent + received;
  int get items => sentItems + receivedItems;
  bool get isEmpty => bytes == 0 && items == 0;

  TrafficCount operator +(TrafficCount other) => TrafficCount(
    sent: sent + other.sent,
    received: received + other.received,
    sentItems: sentItems + other.sentItems,
    receivedItems: receivedItems + other.receivedItems,
  );

  /// What was added since [before]. The share of one purpose may be corrected
  /// downwards; that takes nothing back.
  TrafficCount since(TrafficCount before) => TrafficCount(
    sent: math.max(0, sent - before.sent),
    received: math.max(0, received - before.received),
    sentItems: math.max(0, sentItems - before.sentItems),
    receivedItems: math.max(0, receivedItems - before.receivedItems),
  );

  TrafficCount most(TrafficCount other) => TrafficCount(
    sent: math.max(sent, other.sent),
    received: math.max(received, other.received),
    sentItems: math.max(sentItems, other.sentItems),
    receivedItems: math.max(receivedItems, other.receivedItems),
  );

  List<int> toJson() => [sent, received, sentItems, receivedItems];

  static TrafficCount fromJson(Object? value) {
    final list = (value as List).cast<int>();
    if (list.length != 4 || list.any((n) => n < 0)) {
      throw const FormatException();
    }
    return TrafficCount(
      sent: list[0],
      received: list[1],
      sentItems: list[2],
      receivedItems: list[3],
    );
  }
}

typedef TrafficKey = ({PeerRoute route, TrafficKind kind});
typedef TrafficTable = Map<TrafficKey, TrafficCount>;

/// What the application sent and received, day by day, sealed: it says when
/// and how much this device talks.
class TrafficUsage extends ChangeNotifier {
  TrafficUsage(this._profile, this._engine, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  static const days = 30;

  final PreviewProfile _profile;
  final EngineService _engine;
  final DateTime Function() _now;
  final _seen = <TrafficKey, TrafficCount>{};
  final TrafficTable _total = {};
  final _days = <int, TrafficTable>{};
  DateTime? _since;
  DateTime? _saved;
  Future<void> _order = Future.value();
  bool _changed = false;
  bool _loaded = false;

  /// When counting began.
  DateTime get since => _since ?? _now();

  static int _day(DateTime time) =>
      DateTime.utc(time.year, time.month, time.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;

  Future<SealedText> _file() async => SealedText(
    File(path.join((await _profile.directory()).path, 'traffic')),
    'traffic',
  );

  static Map<String, Object> _encode(TrafficTable table) => {
    for (final MapEntry(:key, :value) in table.entries)
      '${key.route.name}/${key.kind.name}': value.toJson(),
  };

  static TrafficTable _decode(Object? value) => {
    for (final MapEntry(:key, :value) in (value as Map).entries)
      ?_key(key as String): TrafficCount.fromJson(value),
  };

  static TrafficKey? _key(String text) {
    final parts = text.split('/');
    final route = PeerRoute.values.asNameMap()[parts.first];
    final kind = TrafficKind.values.asNameMap()[parts.last];
    return parts.length != 2 || route == null || kind == null
        ? null
        : (route: route, kind: kind);
  }

  Future<void> load() async {
    final text = await (await _file()).load();
    if (text != null) {
      try {
        final value = jsonDecode(text) as Map;
        final total = _decode(value['total']);
        final days = {
          for (final MapEntry(:key, :value) in (value['days'] as Map).entries)
            int.parse(key as String): _decode(value),
        };
        _since = DateTime.fromMillisecondsSinceEpoch(value['since'] as int);
        _total.addAll(total);
        _days.addAll(days);
      } catch (_) {
        // Counting begins again.
      }
    }
    _since ??= _now();
    _loaded = true;
  }

  /// Takes over what the engine counted since the last time.
  Future<void> refresh() {
    final run = _order.then((_) => _refresh());
    _order = run.catchError((Object _) {});
    return run;
  }

  Future<void> _refresh() async {
    if (!_loaded) return;
    final counted = await _engine.traffic();
    final today = _day(_now());
    var added = false;
    for (final MapEntry(key: name, :value) in counted.entries) {
      final key = _key(name);
      if (key == null) continue;
      final before = _seen[key] ?? const TrafficCount();
      final more = value.since(before);
      _seen[key] = value.most(before);
      if (more.isEmpty) continue;
      added = true;
      _total[key] = (_total[key] ?? const TrafficCount()) + more;
      final table = _days[today] ??= {};
      table[key] = (table[key] ?? const TrafficCount()) + more;
    }
    if (added) {
      _changed = true;
      _days.removeWhere((day, _) => day <= today - days || day > today + 1);
      notifyListeners();
    }
    final saved = _saved;
    if (_changed &&
        (saved == null ||
            _now().difference(saved).abs() >= const Duration(minutes: 1))) {
      await _save();
    }
  }

  Future<void> _save() async {
    _changed = false;
    _saved = _now();
    await (await _file()).save(
      jsonEncode({
        'since': since.millisecondsSinceEpoch,
        'total': _encode(_total),
        'days': {
          for (final MapEntry(:key, :value) in _days.entries)
            '$key': _encode(value),
        },
      }),
    );
  }

  /// Before the engine closes.
  Future<void> close() async {
    try {
      await refresh();
      if (_changed) await _save();
    } catch (_) {
      // Only numbers are lost.
    }
  }

  Future<void> reset() {
    final run = _order.then((_) async {
      await _refresh();
      _total.clear();
      _days.clear();
      _since = _now();
      await _save();
      notifyListeners();
    });
    _order = run.catchError((Object _) {});
    return run;
  }

  /// The last [count] days, today last; all of the time if null.
  TrafficTable table(int? count) {
    if (count == null) return _total;
    final sum = <TrafficKey, TrafficCount>{};
    final today = _day(_now());
    for (var day = today - count + 1; day <= today; day++) {
      for (final MapEntry(:key, :value)
          in (_days[day] ?? const <TrafficKey, TrafficCount>{}).entries) {
        sum[key] = (sum[key] ?? const TrafficCount()) + value;
      }
    }
    return sum;
  }

  /// Every one of the last [count] days, today last.
  List<({DateTime day, TrafficCount count})> byDay(int count) {
    final today = _day(_now());
    return [
      for (var day = today - count + 1; day <= today; day++)
        (
          day: DateTime.fromMillisecondsSinceEpoch(
            day * Duration.millisecondsPerDay,
            isUtc: true,
          ),
          count: sumOf(_days[day]?.values ?? const []),
        ),
    ];
  }

  static TrafficCount sumOf(Iterable<TrafficCount> counts) =>
      counts.fold(const TrafficCount(), (a, b) => a + b);
}
