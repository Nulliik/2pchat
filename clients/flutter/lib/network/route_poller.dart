import 'dart:async';

/// One check at a time per overlay. TCP sessions and delivery run independently.
class RoutePoller {
  RoutePoller(this._check);

  final Future<bool> Function() _check;
  Timer? _timer;
  int _stable = 0;
  bool _closed = false;
  bool _running = false;
  bool _again = false;

  Future<void> refresh() async {
    if (_closed) return;
    _timer?.cancel();
    _stable = 0;
    if (_running) {
      _again = true;
      return;
    }
    await _poll();
  }

  Future<void> _poll() async {
    if (_closed) return;
    _running = true;
    try {
      final unchanged = await _check();
      _stable = unchanged ? _stable + 1 : 0;
    } catch (_) {
      // The platform may still be starting. Retry at the short interval.
      _stable = 0;
    } finally {
      _running = false;
      if (!_closed) {
        final delay = _again
            ? Duration.zero
            : Duration(seconds: _stable >= 3 ? 10 : 1);
        _again = false;
        _timer = Timer(delay, _poll);
      }
    }
  }

  void close() {
    _closed = true;
    _timer?.cancel();
  }
}
