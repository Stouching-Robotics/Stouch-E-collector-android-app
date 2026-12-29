// 文件职责（阅读导航）
// 管理MTU协商、实际MTU与安全降级，限制通知/写入的分片容量。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'dart:async';

/// Local ATT diagnostics only: never selects the board's EVENT packet length.
enum MtuSetupStatus { negotiated, fallback, resetRequired, stale }

class MtuSetupResult {
  const MtuSetupResult(this.status, this.safeMtu, this.actualMtu, this.detail);

  final MtuSetupStatus status;
  final int safeMtu;
  final int? actualMtu;
  final String detail;
}

/// A timed-out Dart Future does NOT cancel the native GATT procedure. A caller
/// must cancel that connection before any CCCD/read/write on a fresh fallback
/// connection. Settled errors need no reset. There are no operation retries here.
class MtuNegotiationPolicy {
  MtuNegotiationPolicy({
    this.requestTimeout = const Duration(seconds: 4),
    this.probeTimeout = const Duration(seconds: 2),
  });

  final Duration requestTimeout;
  final Duration probeTimeout;
  static const requestedMtu = 517;
  static const fallbackMtu = 23;

  int _generation = 0;
  int safeMtu = fallbackMtu;
  int? actualMtu;
  Completer<void> _canceled = Completer<void>();

  /// Do not clamp a nonsensical native value into an apparently valid result.
  static int normalize(int value) =>
      value >= fallbackMtu && value <= requestedMtu ? value : fallbackMtu;

  /// Disconnect/reset invalidates late native completions and wakes setup now.
  void reset() {
    _generation++;
    safeMtu = fallbackMtu;
    actualMtu = null;
    if (!_canceled.isCompleted) _canceled.complete();
    _canceled = Completer<void>();
  }

  Future<MtuSetupResult> negotiate({
    required Future<int> Function() request,
    required Future<void> Function() probe,
    required bool Function() isCurrent,
  }) async {
    reset();
    final generation = _generation;
    final canceled = _canceled.future;
    bool current() => generation == _generation && isCurrent();
    const stale = MtuSetupResult(
      MtuSetupStatus.stale,
      fallbackMtu,
      null,
      'connection changed',
    );
    if (!current()) return stale;
    int? actual;
    var stage = 'request';
    try {
      // Future.any observes late errors too, including after disconnect/reset.
      final value = await Future.any<int?>([
        Future<int>.sync(request).timeout(requestTimeout),
        canceled.then<int?>((_) => null),
      ]);
      if (!current() || value == null) return stale;
      if (normalize(value) != value) {
        return MtuSetupResult(
          MtuSetupStatus.fallback,
          fallbackMtu,
          null,
          'invalid native MTU $value',
        );
      }
      actual = value;
      stage = 'INFO probe';
      // Read options let BlueZ observe the real ATT MTU. Ignore INFO contents:
      // neither this read nor CONTROL supplies a client-reported packet length.
      await Future.any<void>([
        Future<void>.sync(probe).timeout(probeTimeout),
        canceled,
      ]);
      if (!current()) return stale;
      actualMtu = actual;
      safeMtu = actual;
      return MtuSetupResult(
        MtuSetupStatus.negotiated,
        safeMtu,
        actualMtu,
        'INFO probe succeeded',
      );
    } on TimeoutException catch (error) {
      if (!current()) return stale;
      actualMtu = actual;
      return MtuSetupResult(
        MtuSetupStatus.resetRequired,
        fallbackMtu,
        actual,
        '$stage watchdog: $error; native procedure may still be pending',
      );
    } catch (error) {
      if (!current()) return stale;
      actualMtu = actual;
      return MtuSetupResult(
        MtuSetupStatus.fallback,
        fallbackMtu,
        actual,
        '$stage failed: $error',
      );
    }
  }
}
