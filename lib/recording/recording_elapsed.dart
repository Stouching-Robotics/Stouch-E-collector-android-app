// 板端统一窗口的权威计时。手机只做短时间插值，绝不以点击按钮的时刻作为起点。
class RecordingElapsed {
  RecordingElapsed({int Function()? monotonicMs})
    : _now = monotonicMs ?? _clock();
  static int Function() _clock() {
    final c = Stopwatch()..start();
    return () => c.elapsedMilliseconds;
  }

  final int Function() _now;
  String? _key;
  int? _sample, _received, _frozen;
  bool _running = false;
  void update(Map<String, dynamic> status, String state) {
    final clock = status['recording_clock_id'];
    final take = status['current_take'];
    final path = status['path'];
    final value = take is int
        ? status['recording_elapsed_ms']
        : status['elapsed_ms'];
    if (clock is! String ||
        clock.isEmpty ||
        clock.length > 96 ||
        !(take is int && take >= 0 || take is String && take.isNotEmpty) ||
        path is! String) {
      clear();
      return;
    }
    final key = '$clock\u0000$take\u0000$path';
    if (key != _key) {
      clear();
      _key = key;
    }
    if (state == 'ARMING') {
      _sample = _received = _frozen = null;
      _running = false;
      return;
    }
    if (value is int && value >= 0 && value <= 9007199254740991) {
      _sample = _frozen = value;
      _received = _now();
      _running = state == 'RECORDING';
    } else if (state == 'RECORDING') {
      _sample = _received = _frozen = null;
      _running = false;
    } else {
      freeze();
    }
  }

  int? get milliseconds => _running && _sample != null && _received != null
      ? _sample! + (_now() - _received!).clamp(0, 3000)
      : _frozen;
  void freeze() {
    _frozen = milliseconds;
    _running = false;
  }

  void clear() {
    _key = null;
    _sample = _received = _frozen = null;
    _running = false;
  }
}

String formatRecordingDuration(int? ms) {
  if (ms == null || ms < 0) return '—';
  final s = ms ~/ 1000;
  return '${(s ~/ 3600).toString().padLeft(2, '0')}:${(s ~/ 60 % 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}
