// 文件职责（阅读导航）
// 实现BLE发现、连接、GATT读写/订阅及断开处理，把字节交给协议层。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:permission_handler/permission_handler.dart';
import 'protocol.dart';
import 'recording_control.dart';
import 'mtu_negotiation.dart';
import 'auxiliary/auxiliary_client.dart';
import 'ble/gatt_profile.dart';

class NearbyDevice {
  const NearbyDevice({
    required this.id,
    required this.name,
    required this.rssi,
    required this.target,
  });
  final String id, name;
  final int rssi;
  final bool target;
}

abstract class BleTransport {
  String get adapterState;
  Stream<String> get adapterChanges;
  Stream<void> get disconnects;
  Stream<List<int>> get notifications;
  Future<void> prepare();
  Stream<NearbyDevice> scan();
  Future<void> connect(String id);

  /// ATT response is delivery only, not collector execution confirmation.
  Future<void> writeControl(List<int> value);
  Future<void> disconnect();
  Future<void> dispose();
}

/// One narrowly classified initial-CCCD repair per device for this app session.
/// Uses the plugin's existing Android-only cache API, which may fail on an OEM.
/// The caller MUST disconnect/reconnect afterwards; this never retries a write.
@visibleForTesting
class GattCacheRepairPolicy {
  final Set<String> _attempted = {};

  static bool isStaleCccdSetup(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains(
          'cannot write client characteristic config descriptor',
        ) &&
        RegExp(r'\(code\s+3\)').hasMatch(text) &&
        text.contains(eventUuid.toLowerCase());
  }

  Future<String?> repair({
    required String deviceId,
    required Object error,
    required bool android,
    required bool receivedNotification,
    required bool controlAttempted,
    required bool Function() isCurrent,
    required Future<void> Function() refresh,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (!android ||
        receivedNotification ||
        controlAttempted ||
        !isCurrent() ||
        !isStaleCccdSetup(error) ||
        !_attempted.add(deviceId)) {
      return null;
    }
    try {
      await refresh().timeout(timeout);
      if (!isCurrent()) return null;
      return '初次状态订阅失败（板端 GATT 句柄可能已变化），已请求刷新此设备的 GATT 缓存；请重新连接后验证。未发送或重发录制指令。原始错误：$error';
    } catch (refreshError) {
      if (!isCurrent()) return null;
      return '初次状态订阅失败，刷新此设备的 GATT 缓存未成功；本次运行不再自动刷新。请重新连接或检查板端服务，未取消配对、未发送或重发录制指令。原始错误：$error；缓存错误：$refreshError';
    }
  }
}

class _MtuResetRequired implements Exception {
  const _MtuResetRequired();
}

class AndroidBleTransport implements BleTransport, AuxiliaryBleTransport {
  AndroidBleTransport({
    FlutterReactiveBle? ble,
    MtuNegotiationPolicy? mtuPolicy,
    Duration postDisconnectDelay = const Duration(milliseconds: 250),
    Duration postScanDelay = const Duration(milliseconds: 200),
  }) : _ble = ble ?? FlutterReactiveBle(),
       _ownsBle = ble == null,
       _mtu = mtuPolicy ?? MtuNegotiationPolicy(),
       _postDisconnectDelay = postDisconnectDelay,
       _postScanDelay = postScanDelay;

  // Shared per FlutterReactiveBle instance so scanner stop -> new BoardSlot
  // connect always observes Android's scanner teardown cooldown.
  static final Expando<DateTime> _lastScanStoppedAt = Expando<DateTime>(
    'androidBleLastScanStoppedAt',
  );

  final FlutterReactiveBle _ble;
  final bool _ownsBle;
  final _gattCacheRepair = GattCacheRepairPolicy();
  final MtuNegotiationPolicy _mtu;
  final Duration _postDisconnectDelay;
  final Duration _postScanDelay;

  /// Technical diagnostics, not a server packet-size contract.
  @override
  int get safeMtu => _mtu.safeMtu;
  int? get actualMtu => _mtu.actualMtu;
  bool _controlAttemptedOnConnection = false;
  final _disconnections = StreamController<void>.broadcast();
  final _notifications = StreamController<List<int>>.broadcast();
  StreamSubscription<ConnectionStateUpdate>? _connection;
  StreamSubscription<List<int>>? _notify;
  Completer<void>? _ready;
  Future<void> _cleanup = Future<void>.value();
  Future<void>? _disposeFuture;
  bool _disposed = false;
  String? _deviceId;
  RvcGattProfile? _gattProfile;
  String?
  _setupDeviceId; // Native MTU/read may still be pending until reset ACK.
  int _epoch = 0, _sdk = 31;
  static const platform = MethodChannel('rv1126/platform');
  @override
  String get adapterState => _ble.status.name;
  @override
  Stream<String> get adapterChanges => _ble.statusStream.map((s) => s.name);
  @override
  Stream<void> get disconnects => _disconnections.stream;
  @override
  Stream<List<int>> get notifications => _notifications.stream;
  void _checkAlive() {
    if (_disposed) throw StateError('BLE transport 已关闭');
  }

  bool _current(int epoch) => !_disposed && epoch == _epoch;

  @override
  Future<void> prepare() async {
    _checkAlive();
    final sdk = await platform.invokeMethod<int>('sdkInt') ?? 31;
    _checkAlive();
    _sdk = sdk;
    final permissions = sdk >= 31
        ? [Permission.bluetoothScan, Permission.bluetoothConnect]
        : [Permission.locationWhenInUse];
    final results = await permissions.request();
    _checkAlive();
    if (results.values.any((s) => !s.isGranted)) {
      throw StateError('蓝牙权限未授予，请在系统应用设置中允许附近设备/位置权限');
    }
    var status = _ble.status;
    if (status == BleStatus.unknown || status == BleStatus.unauthorized) {
      // Permission grant and the native BLE observer update are asynchronous.
      // Do not reject a freshly granted installation using its pre-grant state.
      status = await _ble.statusStream
          .firstWhere(
            (s) => s != BleStatus.unknown && s != BleStatus.unauthorized,
          )
          .timeout(const Duration(seconds: 5), onTimeout: () => _ble.status);
      _checkAlive();
    }
    if (status != BleStatus.ready) {
      throw StateError(switch (status) {
        BleStatus.poweredOff => '手机蓝牙未开启，请先打开蓝牙',
        BleStatus.locationServicesDisabled => '此 Android 版本需要开启系统定位才能扫描 BLE',
        BleStatus.unsupported => '当前设备不支持 BLE（模拟器请使用离线模拟）',
        BleStatus.unauthorized => '蓝牙权限不可用，请检查系统应用设置',
        _ => '蓝牙暂未就绪：${status.name}',
      });
    }
  }

  @override
  Stream<NearbyDevice> scan() {
    _checkAlive();
    final source = _ble
        .scanForDevices(
          withServices: [],
          scanMode: ScanMode.lowLatency,
          requireLocationServicesEnabled: _sdk < 31,
        )
        .map(
          (d) => NearbyDevice(
            id: d.id,
            name: d.name.isEmpty ? '未命名设备' : d.name,
            rssi: d.rssi,
            target:
                isBoardName(d.name) ||
                d.serviceUuids.any((u) => u == Uuid.parse(serviceUuid)),
          ),
        );
    late final StreamController<NearbyDevice> controller;
    StreamSubscription<NearbyDevice>? sub;
    controller = StreamController<NearbyDevice>(
      onListen: () {
        sub = source.listen(
          controller.add,
          onError: controller.addError,
          onDone: () {
            _lastScanStoppedAt[_ble] = DateTime.now();
            unawaited(controller.close());
          },
        );
      },
      onCancel: () async {
        _lastScanStoppedAt[_ble] = DateTime.now();
        await sub?.cancel();
      },
    );
    return controller.stream;
  }

  // Detach synchronously. Asynchronous cancellation must never clear fields
  // belonging to a later connection. Completing ready normally wakes a canceled
  // connect without creating an unobserved error future.
  Future<void> _detach() {
    _gattProfile = null;
    _auxiliaryQueue = Future.value();
    final setupId = _setupDeviceId;
    _setupDeviceId = null;
    if (setupId != null) return _resetPendingConnection(setupId);
    _mtu.reset();
    final notify = _notify, connection = _connection;
    _notify = null;
    _connection = null;
    _deviceId = null;
    final ready = _ready;
    _ready = null;
    if (ready != null && !ready.isCompleted) ready.complete();
    final task = _cleanup.then((_) async {
      Object? failure;
      try {
        await notify?.cancel();
      } catch (error) {
        failure = error;
      }
      try {
        await connection?.cancel();
      } catch (error) {
        failure ??= error;
      }
      if (failure != null) throw failure;
    });
    _cleanup = task.catchError((Object _) {});
    return task;
  }

  @override
  Future<void> connect(String id) async {
    _checkAlive();
    final epoch = ++_epoch; // Capture BEFORE cleanup's first await.
    await _detach().timeout(const Duration(seconds: 5));
    if (!_current(epoch)) return;
    if (_postScanDelay > Duration.zero) {
      final stoppedAt = _lastScanStoppedAt[_ble];
      if (stoppedAt != null) {
        final remaining = _postScanDelay - DateTime.now().difference(stoppedAt);
        if (remaining > Duration.zero) {
          await Future<void>.delayed(remaining);
          if (!_current(epoch)) return;
        }
      }
    }
    try {
      await _connectAttempt(id, epoch, negotiateMtu: true);
    } on _MtuResetRequired {
      if (!_current(epoch)) return;
      final fallbackEpoch = ++_epoch;
      // Future.timeout cannot cancel a native MTU/read. Cancel the old GATT
      // before queueing CCCD or controls. One fresh no-negotiation attempt only;
      // never replay CONTROL. If native cancellation hangs, fail visibly in
      // bounded time rather than silently queueing work on a wedged connection.
      try {
        await _detach().timeout(const Duration(seconds: 5));
      } on TimeoutException {
        if (!_current(fallbackEpoch)) return;
        throw StateError('BLE MTU 超时且旧连接断开未确认；请断开后重新连接');
      } catch (_) {
        if (!_current(fallbackEpoch)) return;
        rethrow;
      }
      if (!_current(fallbackEpoch)) return;
      if (_postDisconnectDelay > Duration.zero) {
        await Future<void>.delayed(_postDisconnectDelay);
      }
      if (!_current(fallbackEpoch)) return;
      debugPrint('RV1126 BLE MTU: fresh connection fallback=23, no INFO probe');
      await _connectAttempt(id, fallbackEpoch, negotiateMtu: false);
    }
  }

  Future<void> _resetPendingConnection(String id) {
    final disconnected = Completer<void>();
    // Register BEFORE canceling. The plugin's broadcast onCancel may return
    // before its native disconnect Future; cancel() alone is not an ACK.
    final observer = _ble.connectedDeviceStream.listen(
      (update) {
        if (update.deviceId == id &&
            update.connectionState == DeviceConnectionState.disconnected &&
            !disconnected.isCompleted) {
          disconnected.complete();
        }
      },
      onError: (Object error) {
        if (!disconnected.isCompleted) disconnected.completeError(error);
      },
    );
    final detached = _detach();
    final reset = Future.wait<void>([
      detached,
      disconnected.future,
    ]).then<void>((_) {}).whenComplete(observer.cancel);
    // Preserve the native ACK fence even if the caller's watchdog expires:
    // a later connect must not bypass a still-unconfirmed native disconnect.
    _cleanup = reset.catchError((Object _) {});
    return reset;
  }

  Future<void> _connectAttempt(
    String id,
    int epoch, {
    required bool negotiateMtu,
  }) async {
    final ready = Completer<void>();
    _ready = ready;
    Object? connectionError;
    void disconnected([Object? error]) {
      if (!_current(epoch)) return;
      _deviceId = null;
      _gattProfile = null;
      _setupDeviceId = null; // Native disconnect already confirmed here.
      _mtu.reset();
      connectionError = error ?? StateError('BLE 连接被关闭');
      // Keep native GATT failure text/code in Android Flutter logs; don't
      // replace a security/auth failure with a generic disconnect diagnosis.
      debugPrint('RV1126 BLE disconnect: $connectionError');
      if (!ready.isCompleted) ready.complete();
      if (!_disconnections.isClosed) _disconnections.add(null);
    }

    try {
      _connection = _ble
          .connectToDevice(
            id: id,
            connectionTimeout: const Duration(seconds: 20),
            servicesWithCharacteristicsToDiscover: {
              // Android discovers the service's full characteristic list;
              // do not require CONTROL here so old boards can still be monitored.
              Uuid.parse(serviceUuid): [],
            },
          )
          .listen(
            (update) {
              if (!_current(epoch)) return;
              if (update.connectionState == DeviceConnectionState.connected &&
                  !ready.isCompleted) {
                ready.complete();
              } else if (update.connectionState ==
                  DeviceConnectionState.disconnected) {
                disconnected(update.failure);
              }
            },
            onError: (Object error) => disconnected(error),
            onDone: () => disconnected(),
          );
      await ready.future.timeout(const Duration(seconds: 22));
      if (!_current(epoch)) return;
      if (connectionError != null) throw connectionError!;
      // 在开始 MTU 操作前先按具体实例确定 GATT 配置。这样后面的 INFO、
      // CCCD、CONTROL 和扩展读写都不再走按 UUID 隐式 resolve 的路径。
      final RvcGattProfile profile;
      try {
        profile = await RvcGattProfile.resolve(ble: _ble, deviceId: id);
      } on RvcGattProfileException {
        if (defaultTargetPlatform == TargetPlatform.android && _current(epoch)) {
          try {
            await _ble.clearGattCache(id).timeout(const Duration(seconds: 3));
          } catch (_) {}
        }
        rethrow;
      }
      if (!_current(epoch)) return;
      if (connectionError != null) throw connectionError!;
      if (identical(_ready, ready)) _ready = null;
      var mtuProbed = false;
      if (negotiateMtu && defaultTargetPlatform == TargetPlatform.android) {
        _setupDeviceId = id;
        final result = await _mtu.negotiate(
          request: () => _ble.requestMtu(
            deviceId: id,
            mtu: MtuNegotiationPolicy.requestedMtu,
          ),
          probe: () => profile.info.read(),
          isCurrent: () => _current(epoch) && connectionError == null,
        );
        if (!_current(epoch)) return;
        if (connectionError != null) throw connectionError!;
        debugPrint(
          'RV1126 BLE MTU: requested=517 actual=${result.actualMtu ?? "unknown"} '
          'safe=${result.safeMtu} ${result.detail}',
        );
        if (result.status == MtuSetupStatus.resetRequired) {
          throw const _MtuResetRequired();
        }
        if (result.status == MtuSetupStatus.stale) return;
        mtuProbed = result.status == MtuSetupStatus.negotiated;
        _setupDeviceId = null; // Request/read settled; in-place CCCD is safe.
      }
      _deviceId = id;
      _gattProfile = profile;
      _controlAttemptedOnConnection = false;
      var receivedNotification = false, handlingNotifyFailure = false;
      Future<void> notificationFailed(Object error) async {
        if (!_current(epoch) || handlingNotifyFailure) return;
        handlingNotifyFailure = true;
        // Keep the native GATT alive until refresh returns; exposing the error
        // earlier would make MonitorController disconnect before refresh.
        final repair = await _gattCacheRepair.repair(
          deviceId: id,
          error: error,
          android: defaultTargetPlatform == TargetPlatform.android,
          receivedNotification: receivedNotification,
          controlAttempted: _controlAttemptedOnConnection,
          isCurrent: () => _current(epoch) && _deviceId == id,
          refresh: () => _ble.clearGattCache(id),
        );
        if (!_current(epoch) || _deviceId != id) return;
        final failure = repair == null ? error : StateError(repair);
        debugPrint('RV1126 BLE notification setup: $failure');
        if (!_notifications.isClosed) _notifications.addError(failure);
        disconnected(failure);
        // Subscription setup never retries in place: disconnect cancels old
        // native/Dart handles; the next ordinary connect discovers fresh ones.
        if (_current(epoch)) {
          ++_epoch;
          try {
            await _detach();
          } catch (cleanupError) {
            debugPrint('RV1126 BLE subscription cleanup: $cleanupError');
          }
        }
      }

      _notify = profile.event.subscribe().listen(
        (bytes) {
          if (_current(epoch) &&
              !handlingNotifyFailure &&
              !_notifications.isClosed) {
            if (!receivedNotification && !mtuProbed && _deviceId == id) {
              // 仅在协商阶段未完成 INFO 探测时补读一次，避免与断连并发产生无意义读操作。
              unawaited(
                profile.info.read().catchError((Object e) {
                  debugPrint('INFO MTU刷新失败: $e');
                  return <int>[];
                }),
              );
            }
            receivedNotification = true;
            _notifications.add(bytes);
          }
        },
        onError: (Object error) => unawaited(notificationFailed(error)),
        onDone: () {
          if (!handlingNotifyFailure) disconnected(StateError('通知订阅已结束'));
        },
      );
    } on _MtuResetRequired {
      rethrow; // The outer connect owns the one safe fallback/reset.
    } catch (error) {
      if (_current(epoch)) {
        ++_epoch;
        try {
          await _detach().timeout(const Duration(seconds: 5));
        } catch (_) {
          /* Preserve the original failure. */
        }
        rethrow;
      }
      // Cancellation superseded this attempt; do not tear down its successor.
    }
  }

  // 扩展操作严格串行，单次原生GATT最长5秒。timeout本身不会取消原生操作，
  // 因此超时后必须结束旧连接，并沿用现有disconnect ACK栅栏再允许重连。
  Future<void> _auxiliaryQueue = Future.value();
  Future<T> _auxiliaryOperation<T>(
    String uuid,
    Future<T> Function(Characteristic) operation,
  ) {
    final id = _deviceId, epoch = _epoch;
    final task = _auxiliaryQueue.then((_) async {
      _checkAlive();
      if (id == null || !_current(epoch) || _deviceId != id) {
        throw StateError('蓝牙连接已变化');
      }
      final characteristic = _gattProfile?.characteristic(uuid);
      if (characteristic == null) {
        throw UnsupportedError('板端不支持扩展接口特征 $uuid');
      }
      try {
        final result = await operation(
          characteristic,
        ).timeout(const Duration(seconds: 5));
        if (!_current(epoch) || _deviceId != id) {
          throw StateError('蓝牙连接已变化，旧结果已丢弃');
        }
        return result;
      } on TimeoutException {
        if (_current(epoch) && _deviceId == id) {
          ++_epoch;
          final reset = _resetPendingConnection(id);
          if (!_disconnections.isClosed) _disconnections.add(null);
          try {
            await reset.timeout(const Duration(seconds: 2));
          } catch (_) {}
        }
        throw StateError('蓝牙扩展操作超时，已结束旧连接；请重连后查看实际结果，不自动重发');
      }
    });
    _auxiliaryQueue = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  @override
  Future<void> writeAuxiliary(List<int> value) {
    if (value.length < 16 || value.length > 512) {
      throw ArgumentError('扩展写入长度无效');
    }
    return _auxiliaryOperation(
      auxiliaryWriteUuid,
      (c) => c.write(List<int>.of(value), withResponse: true),
    );
  }

  @override
  Future<List<int>> readAuxiliary() =>
      _auxiliaryOperation(auxiliaryReadUuid, (c) => c.read());

  @override
  Future<void> writeControl(List<int> value) async {
    _checkAlive();
    if (!isValidControlPacket(value)) {
      throw ArgumentError('无效CONTROL指令');
    }
    final id = _deviceId, epoch = _epoch;
    if (id == null) throw StateError('BLE 未连接');
    if (!_current(epoch) || _deviceId != id) {
      throw StateError('BLE 连接已改变');
    }
    final control = _gattProfile?.control;
    if (control == null || !control.isWritableWithResponse) {
      throw const UnsupportedControlException();
    }
    // Public-control firmware intentionally requires no bond or receiver
    // authorization. Never invoke native pairing, wait for a bond, or retry
    // CONTROL here. Nearby-device permission is still needed for Android BLE.
    if (!_current(epoch) || _deviceId != id) {
      throw StateError('BLE 连接已改变，未尝试发送录制指令，请重新连接');
    }
    _controlAttemptedOnConnection = true;
    await control.write(List<int>.of(value), withResponse: true);
  }

  @override
  Future<void> disconnect() {
    ++_epoch;
    return _detach().timeout(const Duration(seconds: 5));
  }

  @override
  Future<void> dispose() {
    if (_disposeFuture != null) return _disposeFuture!;
    _disposed = true;
    return _disposeFuture = () async {
      try {
        await disconnect();
      } catch (_) {}
      try {
        await _disconnections.close();
      } finally {
        try {
          await _notifications.close();
        } finally {
          if (_ownsBle) await _ble.deinitialize();
        }
      }
    }();
  }
}
