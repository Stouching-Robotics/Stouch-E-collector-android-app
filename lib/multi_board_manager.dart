// 文件职责（阅读导航）
// 管理多台板端的并发 BLE 连接、独立控制器生命周期、共享扫描与实时无缝切换。
// 链路：界面 → MultiBoardManager → 各板独立 MonitorController → BLE传输/协议。

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'ble_transport.dart';
import 'controller.dart';

class BoardSlot {
  BoardSlot({
    required this.id,
    required this.device,
    required this.controller,
    required this.listener,
  });

  final String id;
  NearbyDevice device;
  final MonitorController controller;
  final VoidCallback listener;

  String get displayName {
    final reported = controller.status?.raw['device']?.toString().trim() ?? '';
    if (reported.isNotEmpty && reported != 'rv1126_test') return reported;
    final selectedName = controller.selected?.name.trim() ?? '';
    if (selectedName.isNotEmpty) return selectedName;
    if (device.name.trim().isNotEmpty) return device.name.trim();
    return id;
  }

  String get shortStatus {
    if (!controller.connected) {
      return controller.connecting ? '连接中' : '重连中';
    }
    return switch (controller.status?.state) {
      'RECORDING' => '录制中',
      'ARMING' => '准备中',
      'FLUSHING' => '保存中',
      'BASELINE' => '采基线',
      'IDLE' || 'READY' || 'COMPLETE' => '空闲',
      _ => '已连接',
    };
  }

  bool get isRecording => const [
    'ARMING',
    'RECORDING',
    'FLUSHING',
  ].contains(controller.status?.state);
}

class MultiBoardManager extends ChangeNotifier {
  MultiBoardManager({
    required BleTransport Function() transportFactory,
    MonitorController Function(BleTransport transport)? controllerFactory,
    Duration postScanDelay = Duration.zero,
  }) : _transportFactory = transportFactory,
       _postScanDelay = postScanDelay,
       _controllerFactory = controllerFactory {
    _scanner = _buildController(_transportFactory());
    _scannerListener = _onChildChanged;
    _scanner.addListener(_scannerListener);
  }

  final BleTransport Function() _transportFactory;
  final MonitorController Function(BleTransport transport)? _controllerFactory;
  final Duration _postScanDelay;
  // Android enforces a process-wide 5-scans / 30s quota; share timestamps
  // across the scanner and every board's auto-reconnect rediscovery.
  final List<DateTime> _sharedScanStarts = <DateTime>[];

  late final MonitorController _scanner;
  late final VoidCallback _scannerListener;

  final Map<String, BoardSlot> _slots = <String, BoardSlot>{};
  String? _activeBoardId;
  bool _disposed = false;

  MonitorController _buildController(BleTransport transport) =>
      _controllerFactory?.call(transport) ??
      MonitorController(
        transport: transport,
        scanStarts: _sharedScanStarts,
        postScanDelay: _postScanDelay,
      );

  void _syncRediscoveredIds() {
    final rekeyed = <MapEntry<String, String>>[];
    for (final entry in _slots.entries) {
      final currentId = entry.value.controller.selected?.id;
      if (currentId != null &&
          currentId.isNotEmpty &&
          currentId != entry.key &&
          !_slots.containsKey(currentId)) {
        rekeyed.add(MapEntry(entry.key, currentId));
      }
    }
    for (final change in rekeyed) {
      final slot = _slots.remove(change.key);
      if (slot == null) continue;
      final updated = BoardSlot(
        id: change.value,
        device: slot.controller.selected ?? slot.device,
        controller: slot.controller,
        listener: slot.listener,
      );
      _slots[change.value] = updated;
      if (_activeBoardId == change.key) {
        _activeBoardId = change.value;
      }
    }
  }

  void _onChildChanged() {
    if (_disposed) return;
    _syncRediscoveredIds();
    notifyListeners();
  }

  MonitorController get scanner => _scanner;

  List<BoardSlot> get boards => List<BoardSlot>.unmodifiable(_slots.values);

  bool get hasBoards => _slots.isNotEmpty;

  String? get activeBoardId => _activeBoardId;

  BoardSlot? get activeSlot =>
      _activeBoardId == null ? null : _slots[_activeBoardId];

  MonitorController get activeController => activeSlot?.controller ?? _scanner;

  bool get scanning => _scanner.scanning;

  String get adapterState => _scanner.adapterState;

  List<NearbyDevice> get discoveredDevices => _scanner.devices
      .where((device) => device.target)
      .toList(growable: false);

  BoardSlot? slotFor(String id) => _slots[id];

  bool isManaged(String id) => _slots.containsKey(id);

  Future<void> scan() async {
    if (_disposed) return;
    await _scanner.scan();
  }

  Future<void> stopScan() async {
    if (_disposed) return;
    await _scanner.stopScan();
  }

  /// 连接指定板子；若已有其他板子连接，保留它们的连接并直接切换当前操作视图到新板子。
  Future<void> connectBoard(NearbyDevice device) async {
    if (_disposed) return;
    _syncRediscoveredIds();
    var existing = _slots[device.id];
    if (existing == null &&
        device.name.isNotEmpty &&
        device.name != '未命名设备') {
      for (final slot in _slots.values) {
        if (slot.device.name == device.name ||
            slot.controller.selected?.name == device.name) {
          existing = slot;
          break;
        }
      }
      if (existing != null && existing.id != device.id) {
        _slots.remove(existing.id);
        final migrated = BoardSlot(
          id: device.id,
          device: device,
          controller: existing.controller,
          listener: existing.listener,
        );
        _slots[device.id] = migrated;
        if (_activeBoardId == existing.id) _activeBoardId = device.id;
        existing = migrated;
      }
    }
    if (existing != null) {
      final macChanged = existing.controller.selected?.id != device.id;
      existing.device = device;
      _activeBoardId = existing.id;
      notifyListeners();
      if (macChanged) {
        await existing.controller.disconnect();
        if (_disposed) return;
        await existing.controller.connect(device);
      } else if (!existing.controller.connected && !existing.controller.connecting) {
        await existing.controller.connect(device);
      }
      return;
    }

    final wasScanning = _scanner.scanning;
    if (wasScanning) {
      await _scanner.stopScan();
      if (_postScanDelay > Duration.zero) {
        await Future<void>.delayed(_postScanDelay);
      }
    }
    if (_disposed) return;

    final controller = _buildController(_transportFactory());
    final slot = BoardSlot(
      id: device.id,
      device: device,
      controller: controller,
      listener: _onChildChanged,
    );
    controller.addListener(slot.listener);
    _slots[device.id] = slot;
    _activeBoardId = device.id;
    notifyListeners();
    await controller.connect(device);
  }

  /// 瞬间切换到已连接的另一台板子，不影响其他板子的连接与后台录制。
  void selectBoard(String id) {
    if (_disposed || !_slots.containsKey(id) || _activeBoardId == id) return;
    _activeBoardId = id;
    notifyListeners();
  }

  /// 仅断开并移除指定板子，不影响其他已连接的板子。
  Future<void> disconnectBoard(String id) async {
    final slot = _slots.remove(id);
    if (slot == null) return;
    if (_activeBoardId == id) {
      _activeBoardId = _slots.isEmpty ? null : _slots.keys.first;
    }
    slot.controller.removeListener(slot.listener);
    if (!_disposed) notifyListeners();
    await slot.controller.disconnect();
    slot.controller.dispose();
  }

  Future<void> disconnectAll() async {
    final ids = List<String>.from(_slots.keys);
    for (final id in ids) {
      await disconnectBoard(id);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final slots = List<BoardSlot>.from(_slots.values);
    _slots.clear();
    _activeBoardId = null;
    for (final slot in slots) {
      slot.controller.removeListener(slot.listener);
      slot.controller.dispose();
    }
    _scanner.removeListener(_scannerListener);
    _scanner.dispose();
    super.dispose();
  }
}
