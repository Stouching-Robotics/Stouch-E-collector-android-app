// 文件职责（阅读导航）
// 手机控制状态与命令生命周期：连接、状态新鲜度、套装选择、编号/路径和ACK等待。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'ble_transport.dart';
import 'baseline_control.dart';
import 'glove_init.dart';
import 'log_store.dart';
import 'protocol.dart';
import 'status_presentation.dart';
import 'recording_control.dart';
import 'recording_pairing.dart';
import 'recording/custom_selection.dart';
import 'auxiliary/auxiliary_client.dart';
import 'auxiliary/board_tools_controller.dart';
import 'recording/recording_elapsed.dart';
export 'ble_transport.dart' show NearbyDevice;
export 'recording/custom_selection.dart';

class MonitorController extends ChangeNotifier {
  MonitorController({
    required BleTransport transport,
    SessionLog? logStore,
    this.retryDelay = const Duration(seconds: 2),
    this.firstRecordTimeout = const Duration(seconds: 8),
    this.simulationInterval = const Duration(seconds: 1),
    this.scanDuration = const Duration(seconds: 15),
    this.reconnectScanDuration = const Duration(seconds: 4),
    this.commandTimeout = const Duration(seconds: 25),
    this.postScanDelay = Duration.zero,
    DateTime Function()? scanClock,
    List<DateTime>? scanStarts,
  }) : _transport = transport,
       _scanNow = scanClock ?? DateTime.now,
       _scanStarts = scanStarts ?? <DateTime>[],
       _log = logStore ?? SessionLog() {
    tools = BoardToolsController(
      transport is AuxiliaryBleTransport
          ? transport as AuxiliaryBleTransport
          : null,
      onBeforePreview: (target) async {
        if (target == 'ego.yctc') {
          await flushPendingCustomSelectionSync();
        }
      },
    );
    adapterState = transport.adapterState;
    _adapterSub = transport.adapterChanges.listen((value) {
      if (_disposed) return;
      adapterState = value;
      if (value != 'ready') _scanStarts.clear();
      _changed();
      if (!simulated &&
          selected != null &&
          (connected || connecting) &&
          value != 'ready') {
        _lost('蓝牙适配器不可用：$value');
      }
    }, onError: (Object error) => _event('蓝牙适配器状态失败：$error'));
    _disconnectSub = transport.disconnects.listen((_) {
      if (!simulated && (connected || connecting)) _lost('BLE 链路断开');
    }, onError: (Object error) => _lost('BLE 链路失败：$error'));
    _notifySub = transport.notifications.listen(
      (bytes) {
        if (!simulated) _feed(bytes);
      },
      onError: (Object error) {
        if (!simulated) _lost('通知订阅失败：$error');
      },
    );
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      _reassembler.expire();
      if (connected &&
          !simulated &&
          lastReceived != null &&
          DateTime.now().difference(lastReceived!) >
              const Duration(seconds: 10)) {
        _lost('超过 10 秒没有收到状态，重新连接');
      }
      _changed();
    });
  }

  final BleTransport _transport;
  final DateTime Function() _scanNow;
  late final BoardToolsController tools;
  final RecordingElapsed _recordingElapsed = RecordingElapsed();
  String get recordingDuration =>
      formatRecordingDuration(_recordingElapsed.milliseconds);

  final SessionLog _log;
  final Duration retryDelay,
      firstRecordTimeout,
      simulationInterval,
      scanDuration,
      reconnectScanDuration,
      commandTimeout,
      postScanDelay;
  final _reassembler = FrameReassembler();
  StreamSubscription<NearbyDevice>? _scanSub;
  StreamSubscription<String>? _adapterSub;
  StreamSubscription<void>? _disconnectSub;
  StreamSubscription<List<int>>? _notifySub;
  Timer? _clock, _scanTimer, _simTimer, _retryTimer;
  bool _disposed = false, _wanted = false, _acceptNotifications = false;
  bool _modeChanging = false, _logWanted = false;
  int _generation = 0, _scanGeneration = 0, _retryGeneration = 0;
  int _logGeneration = 0, _modeGeneration = 0, _simSeq = 0;
  int _consecutiveConnectFailures = 0;
  int? _activeAttempt;
  Completer<void>? _attemptCancelled, _firstRecord;
  Future<void> _cleanup = Future<void>.value();
  Future<void> _settings = Future<void>.value();
  Future<void>? _shutdownFuture;
  bool simulated = false,
      scanning = false,
      connecting = false,
      connected = false;
  bool autoReconnect = true, logging = false;
  String phase = '未连接', message = '扫描并连接设备', adapterState = 'unknown';
  String scenario = 'normal';
  final List<NearbyDevice> devices = [];
  final List<DateTime> _scanStarts;
  final Map<String, DateTime> _lastSeen = {};
  final Set<String> _everSeen = {};
  Set<String> _seenBeforeThisScan = {};
  DateTime _scanStartedAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const _scanReplayWindow = Duration(milliseconds: 600);
  static const _staleAfter = Duration(seconds: 8);
  Timer? _scanPrune;
  NearbyDevice? selected;
  BoardStatus? status;
  DateTime? lastReceived;
  int records = 0, missing = 0, reconnects = 0;
  int? _lastSeq;
  int get frames => _reassembler.frames;
  int get badFrames => _reassembler.bad;
  int get droppedMessages => _reassembler.dropped;
  final List<String> events = [];
  String? get logPath => _log.path;

  PendingRecordingCommand? pendingCommand;
  RecordingCommandResult? commandResult;
  final _commandIds = <String>{};
  final _secureRandom = Random.secure();
  final List<Map<String, dynamic>> _simResults = [];
  bool _controlUnavailable = false;
  bool get commandPending => pendingCommand != null;
  Map<String, dynamic> get controlReport {
    final raw = status?.raw['control'];
    return raw is Map<String, dynamic> ? raw : const {};
  }

  /// 采集编号/路径属于状态根节点；control仅描述协议能力和命令确认。
  Map<String, dynamic> get sessionReport {
    final result = Map<String, dynamic>.from(status?.raw ?? const {});
    if (status?.raw['runtime_version'] != 1) {
      for (final key in ['current_take', 'path', 'last_error']) {
        if (result[key] == null || result[key] == '') {
          result[key] = controlReport[key];
        }
      }
    }
    return result;
  }

  bool get profileSupported => controlReport['profiles'] == true;
  bool get customSelectionSupported =>
      controlReport['custom_selection'] == true &&
      status?.raw['selectable_devices'] is List;

  List<SelectableDevice> get selectableDevices {
    final raw = status?.raw['selectable_devices'];
    if (raw is! List) return const [];
    return raw
        .map(SelectableDevice.fromJson)
        .whereType<SelectableDevice>()
        .toList();
  }

  int get selectableCatalogRev {
    final raw = status?.raw['selectable_catalog_rev'];
    return raw is int && raw >= 0 && raw <= 255 ? raw : 0;
  }

  final Set<String> _selectedDeviceIds = <String>{};
  final Set<String> _knownDeviceIds = <String>{};
  bool _customSelectionInitialized = false;
  CustomSyncMode customSyncMode = CustomSyncMode.hardware;
  String? customSourceDeviceId;
  Timer? _customSelectTimer;
  Future<void>? _customSelectInFlight;
  String? _lastSyncedCustomSignature;
  bool _customSelectionDirty = false;

  Set<String> get selectedDeviceIds => Set.unmodifiable(_selectedDeviceIds);

  bool isDeviceSelected(String id) => _selectedDeviceIds.contains(id);

  String? get selectedEgoDeviceId {
    for (final d in selectableDevices) {
      if (d.type == 'ego_yctc' && _selectedDeviceIds.contains(d.id)) {
        return d.id;
      }
    }
    return null;
  }

  String? get activePreviewEgoLabel {
    final egos = selectableDevices
        .where((d) => d.type == 'ego_yctc')
        .toList();
    if (egos.length < 2) return null;
    for (final d in egos) {
      if (_selectedDeviceIds.contains(d.id)) {
        return d.label;
      }
    }
    return egos.first.label;
  }

  void _clearEgoPreviewIfChanged(String? prevEgoId) {
    final nextEgoId = selectedEgoDeviceId;
    if (nextEgoId != prevEgoId && (prevEgoId != null || nextEgoId != null)) {
      tools.clearPreviewForTarget('ego.yctc');
    }
  }

  CustomSelectionValidation get customSelectionValidation =>
      validateCustomSelection(
        devices: selectableDevices,
        selectedIds: _selectedDeviceIds,
        syncMode: customSyncMode,
        sourceDeviceId: customSourceDeviceId,
      );

  /// 正在录制时展示板端确认的自由组合摘要，否则回退当前勾选摘要或旧套餐名。
  String get activeRecordingSummary {
    final custom = status?.raw['custom_selection'];
    if (custom is Map) {
      final summary = custom['summary']?.toString().trim() ?? '';
      if (summary.isNotEmpty) return summary;
    }
    if (customSelectionSupported &&
        customSelectionValidation.summary.isNotEmpty) {
      return customSelectionValidation.summary;
    }
    return recordingOptions
            .where((o) => o['id'] == selectedProfile)
            .firstOrNull?['title']
            ?.toString() ??
        selectedProfile;
  }

  /// 当前所有实际已连接、可预览的相机分组，不受勾选或旧套餐限制。
  List<String> get availablePreviewGroups {
    final groups = <String>[];
    void addGroup(String g) {
      if (g.isNotEmpty && !groups.contains(g)) groups.add(g);
    }

    if (customSelectionSupported) {
      for (final dev in selectableDevices) {
        if (dev.previewGroup.isNotEmpty) addGroup(dev.previewGroup);
      }
      return groups;
    }

    final components = status?.raw['components'];
    final devices = status?.raw['devices'];
    bool isGroupConnected(String g) {
      if (components is Map) {
        for (final entry in components.entries) {
          final k = entry.key?.toString() ?? '';
          final v = entry.value;
          if (k.startsWith('$g/') && v is Map && v['connected'] == true) {
            return true;
          }
        }
      }
      if (devices is Map) {
        final d = devices[g];
        if (d is Map && d['connected'] == true) return true;
      }
      if (g == 'ego') {
        return status?.egoConnected == true || status?.cameraConnected == true;
      }
      return false;
    }

    final targets = status?.raw['preview_targets'];
    if (targets is List) {
      for (final item in targets) {
        final s = item?.toString() ?? '';
        final dot = s.indexOf('.');
        if (dot > 0) {
          final g = s.substring(0, dot);
          if (isGroupConnected(g)) addGroup(g);
        }
      }
    }
    if (groups.isEmpty &&
        (status?.egoConnected == true || status?.cameraConnected == true)) {
      addGroup('ego');
    }
    return groups;
  }

  bool get _selectionLocked =>
      commandPending ||
      const [
        'ARMING',
        'RECORDING',
        'FLUSHING',
        'BASELINE',
        'CLEANING',
      ].contains(status?.state);

  void toggleSelectableDevice(String id) {
    if (_selectionLocked) return;
    final devices = selectableDevices;
    SelectableDevice? target;
    for (final d in devices) {
      if (d.id == id) {
        target = d;
        break;
      }
    }
    if (target == null) return;
    final prevEgoId = selectedEgoDeviceId;
    if (_selectedDeviceIds.contains(id)) {
      _selectedDeviceIds.remove(id);
    } else {
      // 不支持多 Ego 同时录制：勾选新 Ego 时自动互斥取消其它 Ego。
      if (target.type == 'ego_yctc') {
        for (final d in devices) {
          if (d.type == 'ego_yctc' && d.id != id) {
            _selectedDeviceIds.remove(d.id);
          }
        }
      }
      _selectedDeviceIds.add(id);
    }
    _reconcileSyncSource(devices);
    _clearEgoPreviewIfChanged(prevEgoId);
    _scheduleCustomSelectionSync();
    _changed();
  }

  void selectAllSelectableDevices(bool selectAll) {
    if (_selectionLocked) return;
    final prevEgoId = selectedEgoDeviceId;
    final devices = selectableDevices;
    _selectedDeviceIds.clear();
    if (selectAll) {
      var egoPicked = false;
      for (final d in devices) {
        if (d.type == 'ego_yctc') {
          if (egoPicked) continue;
          egoPicked = true;
        }
        _selectedDeviceIds.add(d.id);
      }
    }
    _reconcileSyncSource(devices);
    _clearEgoPreviewIfChanged(prevEgoId);
    _scheduleCustomSelectionSync();
    _changed();
  }

  void setCustomSyncMode(CustomSyncMode mode) {
    if (_selectionLocked || customSyncMode == mode) return;
    customSyncMode = mode;
    _scheduleCustomSelectionSync();
    _changed();
  }

  void setCustomSourceDeviceId(String? deviceId) {
    if (_selectionLocked || customSourceDeviceId == deviceId) return;
    customSourceDeviceId = deviceId;
    _scheduleCustomSelectionSync();
    _changed();
  }

  bool _canSyncCustomSelection() =>
      !_disposed &&
      !simulated &&
      connected &&
      customSelectionSupported &&
      controlSupported &&
      !_controlUnavailable &&
      !commandPending &&
      status?.state == 'IDLE';

  void _cancelCustomSelectionSync({bool clearSynced = false}) {
    _customSelectTimer?.cancel();
    _customSelectTimer = null;
    if (clearSynced) {
      _lastSyncedCustomSignature = null;
      _customSelectionDirty = false;
    }
  }

  void _scheduleCustomSelectionSync() {
    _cancelCustomSelectionSync();
    if (!_canSyncCustomSelection()) return;
    final v = customSelectionValidation;
    if (!v.valid) return;
    final rev = selectableCatalogRev;
    final sig = '${v.mask}:${v.flags}:$rev';
    final boardCustom = status?.raw['custom_selection'];
    if (_lastSyncedCustomSignature == sig ||
        (boardCustom is Map &&
            boardCustom['rev'] == rev &&
            boardCustom['mask'] == v.mask &&
            boardCustom['flags'] == v.flags)) {
      _lastSyncedCustomSignature = sig;
      _customSelectionDirty = false;
      return;
    }
    _customSelectionDirty = true;
    _customSelectTimer = Timer(const Duration(milliseconds: 250), () {
      _customSelectTimer = null;
      unawaited(_flushCustomSelectionSync());
    });
  }

  Future<void> flushPendingCustomSelectionSync() async {
    final hadPendingTimer = _customSelectTimer != null;
    _customSelectTimer?.cancel();
    _customSelectTimer = null;
    final inFlight = _customSelectInFlight;
    if (inFlight != null) {
      try {
        await inFlight;
      } catch (_) {}
    }
    if ((hadPendingTimer || _customSelectionDirty) &&
        _canSyncCustomSelection()) {
      await _flushCustomSelectionSync();
    }
  }

  Future<void> _flushCustomSelectionSync() async {
    if (!_canSyncCustomSelection()) return;
    final v = customSelectionValidation;
    if (!v.valid) return;
    final rev = selectableCatalogRev;
    final sig = '${v.mask}:${v.flags}:$rev';
    final boardCustom = status?.raw['custom_selection'];
    if (_lastSyncedCustomSignature == sig ||
        (boardCustom is Map &&
            boardCustom['rev'] == rev &&
            boardCustom['mask'] == v.mask &&
            boardCustom['flags'] == v.flags)) {
      _lastSyncedCustomSignature = sig;
      _customSelectionDirty = false;
      return;
    }

    late List<int> bytes;
    late String id;
    do {
      bytes = List<int>.generate(8, (_) => _secureRandom.nextInt(256));
      id = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    } while (!_commandIds.add(id));

    final packet = encodeCustomControlCommand(
      'select',
      bytes,
      deviceMask: v.mask,
      flags: v.flags,
      catalogRev: rev,
    );
    final prev = _customSelectInFlight;
    final gen = _generation;
    late final Future<void> next;
    next = () async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      if (gen != _generation || !_canSyncCustomSelection()) {
        return;
      }
      try {
        await _transport.writeControl(packet);
        if (!_disposed && gen == _generation) {
          _lastSyncedCustomSignature = sig;
          _customSelectionDirty = false;
        }
      } catch (_) {
        // Best-effort live sync: never lock checkboxes or surface recording errors.
      } finally {
        if (identical(_customSelectInFlight, next)) {
          _customSelectInFlight = null;
        }
      }
    }();
    _customSelectInFlight = next;
    await next;
  }

  void _reconcileSyncSource(List<SelectableDevice> devices) {
    final selected = devices
        .where((d) => _selectedDeviceIds.contains(d.id))
        .toList();
    final candidates = syncSourceCandidates(selected);
    if (candidates.isEmpty) {
      customSourceDeviceId = null;
    } else if (!candidates.any((d) => d.id == customSourceDeviceId)) {
      customSourceDeviceId = candidates.first.id;
    }
  }

  void _syncCustomSelection() {
    if (!customSelectionSupported) return;
    final prevEgoId = selectedEgoDeviceId;
    final devices = selectableDevices;
    final currentIds = devices.map((d) => d.id).toSet();
    _selectedDeviceIds.removeWhere((id) => !currentIds.contains(id));

    if (!_customSelectionInitialized) {
      if (devices.isNotEmpty) {
        final boardCustom = status?.raw['custom_selection'];
        final rev = selectableCatalogRev;
        var restored = false;
        if (boardCustom is Map && boardCustom['rev'] == rev) {
          final rawIds = boardCustom['device_ids'];
          if (rawIds is List) {
            final validSelected = rawIds
                .map((e) => e?.toString() ?? '')
                .where((id) => id.isNotEmpty && currentIds.contains(id))
                .toList();
            if (validSelected.isNotEmpty) {
              var egoPicked = false;
              for (final id in validSelected) {
                SelectableDevice? dev;
                for (final candidate in devices) {
                  if (candidate.id == id) {
                    dev = candidate;
                    break;
                  }
                }
                if (dev == null) continue;
                if (dev.type == 'ego_yctc') {
                  if (egoPicked) continue;
                  egoPicked = true;
                }
                _selectedDeviceIds.add(id);
              }
              final rawSync = boardCustom['sync_mode']?.toString();
              if (rawSync == 'software') {
                customSyncMode = CustomSyncMode.software;
              } else if (rawSync == 'hardware') {
                customSyncMode = CustomSyncMode.hardware;
              }
              if (boardCustom['source_mode'] == 'explicit' &&
                  boardCustom['source_index'] is int) {
                final srcIdx = boardCustom['source_index'] as int;
                for (final d in devices) {
                  if (d.index == srcIdx && _selectedDeviceIds.contains(d.id)) {
                    customSourceDeviceId = d.id;
                    break;
                  }
                }
              }
              final boardMask = boardCustom['mask'];
              final boardFlags = boardCustom['flags'];
              if (boardMask is int && boardFlags is int) {
                _lastSyncedCustomSignature = '$boardMask:$boardFlags:$rev';
              }
              restored = _selectedDeviceIds.isNotEmpty;
            }
          }
        }
        if (!restored) {
          var egoPicked = false;
          for (final d in devices) {
            if (d.type == 'ego_yctc') {
              if (egoPicked) continue;
              egoPicked = true;
            }
            _selectedDeviceIds.add(d.id);
          }
        }
        _knownDeviceIds
          ..clear()
          ..addAll(currentIds);
        _reconcileSyncSource(devices);
        _clearEgoPreviewIfChanged(prevEgoId);
        _customSelectionInitialized = true;
      }
      return;
    }

    // 新插入的设备默认自动勾选（若已选 Ego 则不再自动勾第二台 Ego），用户手动取消的保持取消。
    final newlyAdded = currentIds.difference(_knownDeviceIds);
    if (newlyAdded.isNotEmpty) {
      var hasEgo = devices.any(
        (d) => d.type == 'ego_yctc' && _selectedDeviceIds.contains(d.id),
      );
      for (final d in devices) {
        if (!newlyAdded.contains(d.id)) continue;
        if (d.type == 'ego_yctc') {
          if (hasEgo) {
            continue;
          }
          hasEgo = true;
        }
        _selectedDeviceIds.add(d.id);
      }
    }
    _reconcileSyncSource(devices);
    _clearEgoPreviewIfChanged(prevEgoId);
    _knownDeviceIds
      ..clear()
      ..addAll(currentIds);
  }

  List<Map<String, dynamic>> get recordingOptions {
    final value =
        status?.raw['recording_options'] ?? controlReport['recording_options'];
    return value is List
        ? value
              .whereType<Map>()
              .map((v) => Map<String, dynamic>.from(v))
              .toList()
        : const [];
  }

  String _profileChoice = '';
  // 保存用户选的录制入口，由板端上报的选项决定实际组合。
  String _profileCategoryChoice = '';

  static String _categoryOfProfile(String profile) {
    if (profile == 'ego_glove_wrist') return 'wrist';
    if (profile == 'ego_wrist') return 'ego_wrist';
    if (profile == 'ego') return 'ego';
    if (profile == 'ego_finger') return 'fingers';
    if (profile == 'ego_glove' || profile.startsWith('gloves')) return 'gloves';
    if (profile.startsWith('grippers')) return 'grippers';
    return '';
  }

  List<String> get recordingCategories {
    final advertised = recordingOptions
        .map((option) => _categoryOfProfile(option['id']?.toString() ?? ''))
        .where((category) => category.isNotEmpty)
        .toSet();
    if (advertised.isNotEmpty ||
        status == null ||
        status!.deviceStatusUnavailable) {
      return advertised.toList();
    }
    // Some older senders omit recording_options. Their observed device state
    // can still populate the cards. START uses the advertised readiness gate.
    final device = status!;
    final hands = [gloveInit.left, gloveInit.right];
    final kinds = hands
        .where((hand) => hand.present == true)
        .map((hand) => hand.kind);
    if (kinds.contains('fingertip')) return ['fingers'];
    final unassigned = device.gloves['unassigned'];
    if (hands.any((hand) => hand.present == true) ||
        device.leftConnected ||
        device.rightConnected ||
        device.gloves['connected'] == true ||
        (unassigned is List && unassigned.isNotEmpty)) {
      return ['gloves'];
    }
    if (device.gripper1Connected || device.gripper2Connected) {
      return ['grippers'];
    }
    if (device.egoConnected || device.cameraConnected) return ['ego'];
    return [];
  }

  /// 仅保留板端当前真实已接入硬件对应的录制大类（防止老固件在零设备时把占位套餐全展示出来）。
  List<String> get connectedRecordingCategories {
    final s = status;
    if (s == null || s.deviceStatusUnavailable) return const [];
    final hasEgo = s.egoConnected || s.cameraConnected;
    final leftGlove = gloveInit.left.present == true || s.leftConnected;
    final rightGlove = gloveInit.right.present == true || s.rightConnected;
    final glovesCount = s.gloves['connected'];
    final hasAnyHand =
        leftGlove ||
        rightGlove ||
        glovesCount == true ||
        (glovesCount is int && glovesCount > 0);
    final isFinger =
        gloveInit.left.kind == 'fingertip' ||
        gloveInit.right.kind == 'fingertip';
    final hasGloves = hasAnyHand && !isFinger;
    final hasFingers = hasAnyHand && isFinger;
    final handRgb = s.raw['hand_rgb'];
    final hasWrist =
        handRgb is Map &&
        handRgb['connected'] is int &&
        (handRgb['connected'] as int) > 0;
    final umiCount = s.raw['umi_count'];
    final hasUmi =
        s.gripper1Connected ||
        s.gripper2Connected ||
        (umiCount is int && umiCount > 0);

    bool presentFor(String cat) => switch (cat) {
      'ego' => hasEgo,
      'gloves' => hasGloves,
      'fingers' => hasFingers,
      'ego_wrist' => hasWrist,
      'wrist' => hasGloves && hasWrist,
      'grippers' => hasUmi,
      _ => false,
    };

    return recordingCategories.where(presentFor).toList();
  }

  String get selectedProfileCategory {
    final categories = recordingCategories;
    if (categories.contains(_profileCategoryChoice)) {
      return _profileCategoryChoice;
    }
    final category = _categoryOfProfile(selectedProfile);
    if (categories.contains(category)) return category;
    return categories.isEmpty ? '' : categories.first;
  }

  String get selectedProfile {
    if (_profileChoice.isNotEmpty &&
        recordingOptions.any((v) => v['id'] == _profileChoice)) {
      return _profileChoice;
    }
    if (_profileCategoryChoice.isNotEmpty &&
        recordingCategories.contains(_profileCategoryChoice)) {
      return '';
    }
    final boardProfile = status?.raw['selected_profile']?.toString() ?? '';
    if (recordingOptions.any((option) => option['id'] == boardProfile)) {
      return boardProfile;
    }
    return '';
  }

  bool get selectedProfileReady => recordingOptions.any(
    (v) => v['id'] == selectedProfile && v['ready'] == true,
  );

  /// 手机暂选组合与板端当前组合可能不同。提示跟随暂选项，
  /// 但“就绪”仍取板端上报，开始时原子切换并再次核验设备和存储。
  String? get selectedProfileHint {
    if (customSelectionSupported) {
      if (!controlSupported ||
          !connected ||
          !statusFresh ||
          status?.deviceStatusUnavailable == true ||
          commandPending ||
          status?.state != 'IDLE') {
        return null;
      }
      if (status?.sdMounted != true) return 'SD 卡未挂载，开始录制已禁用';
      if (status?.sdRecordingBlocked == true) return status!.sdBlockReason;
      if (status?.sd['writable'] == false) return 'SD 卡只读，开始录制已禁用';
      if (selectableDevices.isEmpty) return '暂未识别到采集设备，请检查 USB 连接';
      final v = customSelectionValidation;
      if (!v.valid) return v.error;
      return '已选 ${v.selectedCount} 项设备，点击开始即可录制';
    }
    if (!profileSupported ||
        !controlSupported ||
        !connected ||
        !statusFresh ||
        status?.deviceStatusUnavailable == true ||
        commandPending ||
        ![
          'WAIT_DEVICES',
          'CLEANING',
          'INITIALIZING',
          'READY',
          'COMPLETE',
          'FAULT',
        ].contains(status?.state)) {
      return null;
    }
    if (status?.sdMounted != true) return 'SD 卡未挂载，开始录制已禁用';
    if (status?.sdRecordingBlocked == true) return status!.sdBlockReason;
    if (status?.sd['writable'] == false) return 'SD 卡只读，开始录制已禁用';
    final options = recordingOptions.where((v) => v['id'] == selectedProfile);
    if (options.isEmpty) return '等待可录制套装连接并完成初始化';
    final option = options.first;
    if (option['ready'] != true) {
      final reason = option['reason']?.toString() ?? '';
      return reason.isNotEmpty ? reason : '所选套装尚未就绪，请查看组件状态';
    }
    if (selectedProfile != sessionReport['selected_profile']) {
      return '已选择${option['title']}；开始时由板端切换组合并再次核验';
    }
    return _nativeReady ? '所选套装已就绪，可开始录制' : '所选设备已就绪，等待板端完成状态确认';
  }

  void chooseRecordingProfile(String id) {
    if (commandPending ||
        ['ARMING', 'RECORDING', 'FLUSHING'].contains(status?.state)) {
      return;
    }
    if (recordingOptions.any((v) => v['id'] == id)) {
      _profileChoice = id;
      final category = _categoryOfProfile(id);
      if (category.isNotEmpty) _profileCategoryChoice = category;
      _changed();
    }
  }

  /// 选择一个录制入口。录制指令在按下开始时发送。
  void chooseRecordingCategory(String category) {
    if (!recordingCategories.contains(category)) return;
    if (commandPending ||
        ['ARMING', 'RECORDING', 'FLUSHING'].contains(status?.state)) {
      return;
    }
    _profileCategoryChoice = category;
    _profileChoice = _preferredProfileForCategory(category) ?? '';
    _changed();
  }

  String? _preferredProfileForCategory(String category) {
    final options = recordingOptions
        .where((v) => _categoryOfProfile('${v['id']}') == category)
        .toList();
    if (options.isEmpty) return null;
    Map<String, dynamic>? find(String id) {
      for (final option in options) {
        if (option['id'] == id) return option;
      }
      return null;
    }

    final withEgo =
        find('${category}_ego') ??
        find(
          category == 'gloves'
              ? 'ego_glove'
              : category == 'fingers'
              ? 'ego_finger'
              : '',
        );
    final base = find(category);
    if (withEgo?['ready'] == true) return '${withEgo!['id']}';
    if (base?['ready'] == true) return '${base!['id']}';
    // 未就绪时仍选基础组合，让状态提示聚焦手套或夹爪本身；
    // 如果板端只提供了带 ego 的组合，再退回该组合。
    if (base != null) return '${base['id']}';
    return '${options.first['id']}';
  }

  void _syncProfileChoiceForCategory() {
    // 保留仍可用的入口，跟随板端更新该入口的录制组合。
    if (!recordingCategories.contains(_profileCategoryChoice)) {
      _profileCategoryChoice = '';
    }
    final category = selectedProfileCategory;
    if (category.isEmpty) return;
    final preferred = _preferredProfileForCategory(category);
    if (preferred != null && preferred != _profileChoice) {
      _profileChoice = preferred;
    }
  }

  String get displayedTake {
    final active = ['ARMING', 'RECORDING', 'FLUSHING'].contains(status?.state);
    final value = sessionReport[active ? 'current_take' : 'next_take'];
    return (value?.toString().isNotEmpty ?? false)
        ? value.toString()
        : (sessionReport['current_take']?.toString() ?? '—');
  }

  String get displayedDirectory {
    final active = ['ARMING', 'RECORDING', 'FLUSHING'].contains(status?.state);
    return sessionReport[active ? 'path' : 'next_path']?.toString() ??
        sessionReport['output_root']?.toString() ??
        sessionReport['path']?.toString() ??
        '—';
  }

  bool get controlSupported =>
      !_controlUnavailable &&
      controlReport['supported'] == true &&
      controlReport['version'] is int &&
      controlReport['version'] == 1;
  bool get statusFresh =>
      lastReceived != null &&
      DateTime.now().difference(lastReceived!) < const Duration(seconds: 3);
  bool get _fixture =>
      !simulated &&
      status?.raw['_test_sender'] is Map &&
      (status!.raw['_test_sender'] as Map)['payload'] == 'fixture';
  bool get _canCommand =>
      !_disposed &&
      !_modeChanging &&
      connected &&
      statusFresh &&
      controlSupported &&
      status?.deviceStatusUnavailable != true &&
      !_fixture &&
      !commandPending;
  AdcBaselineControl get adcBaseline =>
      AdcBaselineControl.fromJson(controlReport['adc_baseline']);
  bool get _baselineIdentitiesMatch {
    final board = status;
    if (board == null) return false;
    final baseline = adcBaseline;
    bool matches(Map<String, dynamic> glove, AdcBaselineHand hand) {
      final connected = glove['connected'] == true;
      if (connected != (hand.present == true)) return false;
      if (!connected) return true;
      final serial = glove['serial'];
      return serial is String &&
          serial.trim().isNotEmpty &&
          serial == hand.serial;
    }

    return matches(board.left, baseline.left) &&
        matches(board.right, baseline.right);
  }

  bool get _nativeRuntime => status?.raw['runtime_version'] == 1;
  // COMPLETE是上次会话已保存；板端仍可接受下一次START，不能把完成态当成未初始化。
  bool get _nativeReady =>
      _nativeRuntime && const ['READY', 'COMPLETE'].contains(status?.state);
  bool get baselineSupported => _nativeRuntime
      ? status?.raw['baseline_supported'] == true
      : adcBaseline.supported;

  bool get canCollectBaseline => _nativeRuntime
      ? _canCommand && _nativeReady && baselineSupported
      : _canCommand &&
            !simulated &&
            status?.state == 'IDLE' &&
            adcBaseline.supported &&
            !adcBaseline.reportedBusy &&
            adcBaseline.hasGloves &&
            _baselineIdentitiesMatch;
  String get baselineExplanation {
    if (simulated || _fixture) return '测试数据不支持基线采集';
    if (!connected) return '连接设备后可采集';
    if (!statusFresh) return '等待最新状态';
    // 新版基线是四路触觉相机的当前 JPEG，不再套用参考 App 的手套 ADC 业务。
    if (_nativeRuntime) {
      if (!controlSupported || status?.raw['baseline_supported'] != true) {
        return '板端未启用触觉图像基线';
      }
      if (commandPending || status?.state == 'BASELINE') {
        return '正在采集四路触觉图像，请等待持久化完成';
      }
      if (!_nativeReady) return '设备 READY 后可手动提取四路触觉图像';
      return status?.raw['baseline_valid'] == true
          ? '本次连接已有基线，可手动重新提取'
          : '手动提取夹爪1、夹爪2的四路触觉图像，按当前连接保存';
    }
    if (!controlSupported || !adcBaseline.supported) return '此设备暂不支持触觉基线';
    if (commandPending || adcBaseline.reportedBusy) return '等待板端完成当前操作';
    if (status?.state != 'IDLE') return '停止录制并等待空闲后可采集';
    if (!adcBaseline.hasGloves) return '接入手套后可采集';
    if (!_baselineIdentitiesMatch) return '等待手套身份状态更新';
    return '基线按手套序列号保存在板端';
  }

  GloveInitGate get gloveInit =>
      GloveInitGate.fromJson(controlReport['glove_init']);
  Duration get statusElapsed => lastReceived == null
      ? const Duration(days: 1)
      : DateTime.now().difference(lastReceived!);
  String get gloveInitExplanation => gloveInit.explanationAt(statusElapsed);

  /// 录制对象是 ego、夹爪1、夹爪2，不是手套初始化流程。
  /// 设备身份和相机/YCTC完整性由板端 collector 在 START 时校验。
  bool get canStartRecording =>
      _canCommand &&
      !adcBaseline.inhibitsRecording &&
      (customSelectionSupported
          ? customSelectionValidation.valid &&
                status?.state == 'IDLE' &&
                status?.sdMounted == true &&
                status?.sdRecordingBlocked != true &&
                status?.sdSpaceExhausted != true &&
                status?.sd['writable'] != false
          : (profileSupported
                    ? selectedProfileReady &&
                          (_nativeRuntime
                              ? selectedProfile !=
                                        sessionReport['selected_profile'] ||
                                    _nativeReady
                              : status?.state == 'IDLE') &&
                          ![
                            'ARMING',
                            'RECORDING',
                            'FLUSHING',
                            'BASELINE',
                          ].contains(status?.state)
                    : (_nativeRuntime ? _nativeReady : status?.state == 'IDLE')) &&
                status?.sdMounted == true &&
                status?.sdRecordingBlocked != true &&
                status?.sdSpaceExhausted != true &&
                status?.sd['writable'] != false &&
                // 新协议不再有 glove_init；迁移期间如果旧板仍发送该字段，
                // 保留旧门禁，避免把旧固件的安全约束静默绕过。
                ((profileSupported &&
                        (selectedProfile == 'ego' ||
                            selectedProfile == 'ego_wrist')) ||
                    (!controlReport.containsKey('glove_init')
                        ? _nativeRuntime &&
                              [1, 2].contains(status?.raw['roles_version'])
                        : gloveInit.canRecordAt(statusElapsed))));
  bool get canStopRecording =>
      _canCommand &&
      !adcBaseline.inhibitsRecording &&
      (status?.state == 'RECORDING' ||
          (_nativeRuntime && status?.state == 'ARMING'));
  String get controlExplanation {
    if (_fixture) return '发送端是合成测试载荷，禁止向真实板子发送录制指令';
    if (status == null) return '连接开发板并等待实际状态后才可控制录制';
    if (status?.sdSpaceExhausted == true) return 'SD卡空间用尽，无法录制';
    if (status?.sdRecordingBlocked == true) return status!.sdBlockReason;
    final runtimeHint = selectedProfileHint ?? runtimeStatusHint(status);
    if (runtimeHint != null) return runtimeHint;
    if (!controlReport.containsKey('supported') || _controlUnavailable) {
      return '旧板端不支持录制控制；仍可查看状态';
    }
    if (controlReport['version'] != 1) return '板端控制协议版本不支持';
    if (!controlSupported) return '板端录制控制不可用，请检查采集进程与控制协议版本';
    if (!connected) return '连接已断开，缓存状态不可用于录制控制';
    if (!statusFresh) return '状态已过期（≥3 秒），开始/停止均已禁用；请检查连接和实际录制状态';
    if (commandPending) return '等待板端采集进程确认；BLE 写入响应不代表录制成功';
    if (status?.state == 'BOOT_CALIB' || status?.state == 'FLUSHING') {
      return '板端正在标定或写盘，请等待实际状态更新';
    }
    if (_nativeRuntime && status?.state == 'ARMING') {
      return '正在预热采集编码管线；可停止取消，本阶段不计正式录制时间';
    }
    if (status?.state != 'IDLE' &&
        status?.state != 'READY' &&
        status?.state != 'RECORDING') {
      return '当前实际状态不允许开始/停止录制';
    }
    if ((status?.state == 'IDLE' || _nativeReady) &&
        status?.sdMounted != true) {
      return 'SD 卡未挂载，开始录制已禁用';
    }
    if (status?.state == 'IDLE' &&
        !controlReport.containsKey('glove_init') &&
        ![1, 2].contains(status?.raw['roles_version'])) {
      return '板端未声明 ego、夹爪1、夹爪2角色协议，开始录制已禁用';
    }
    if (status?.state == 'IDLE' &&
        !(profileSupported &&
            (selectedProfile == 'ego' || selectedProfile == 'ego_wrist')) &&
        controlReport.containsKey('glove_init') &&
        !gloveInit.canRecordAt(statusElapsed)) {
      return gloveInitExplanation;
    }
    if (_nativeReady && status?.sd['writable'] == false) {
      return 'SD 卡只读，开始录制已禁用';
    }
    return simulated ? '离线演示：指令和状态仅为模拟，不控制硬件' : '按所选组合录制 · 设备完整性由板端再次核验';
  }

  Future<void> startRecording() => _sendRecordingCommand('start');
  Future<void> stopRecording() => _sendRecordingCommand('stop');
  Future<void> collectBaseline() => _sendRecordingCommand('baseline');

  Future<void> _sendRecordingCommand(String action) {
    // Claim synchronously before any await or listener re-entry.
    _cancelCustomSelectionSync();
    tools.cancel('录制控制优先，已取消扩展任务');
    final allowed = switch (action) {
      'start' => canStartRecording,
      'stop' => canStopRecording,
      'baseline' => canCollectBaseline,
      _ => false,
    };
    if (!allowed) {
      return Future<void>.value();
    }
    late List<int> bytes;
    late String id;
    do {
      bytes = List<int>.generate(8, (_) => _secureRandom.nextInt(256));
      id = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    } while (!_commandIds.add(id));
    final useCustomStart = action == 'start' && customSelectionSupported;
    final validation = useCustomStart ? customSelectionValidation : null;
    final command = PendingRecordingCommand(
      id,
      action,
      profile: action == 'start' && !useCustomStart && profileSupported
          ? selectedProfile
          : null,
      customDeviceMask: validation?.mask,
      customFlags: validation?.flags,
      customCatalogRev: useCustomStart ? selectableCatalogRev : null,
    );
    pendingCommand = command;
    commandResult = null;
    if (action == 'stop') {
      // 按下停止瞬间立刻冻结手机端计时插值，避免等待 BLE 回包期间多跳 1~3 秒。
      _recordingElapsed.freeze();
    }
    command.deadline = Timer(commandTimeout, () {
      if (identical(pendingCommand, command)) {
        _finishCommand(
          command,
          message: '等待板端确认超时：执行结果未知，不自动重发；请检查实际状态后再操作',
          code: 'timeout',
        );
      }
    });
    // Begin the write before notifying listeners so a synchronous disconnect
    // cannot cause a canceled command to be dispatched on a later connection.
    unawaited(_writeRecordingCommand(command, bytes));
    _changed();
    return command.done.future;
  }

  Future<void> _writeRecordingCommand(
    PendingRecordingCommand command,
    List<int> bytes,
  ) async {
    try {
      if (simulated) {
        await Future<void>.delayed(Duration.zero);
        if (!identical(pendingCommand, command) || !simulated || !connected) {
          return;
        }
        final start = command.action == 'start';
        final ok = !start || scenario != 'missing';
        if (ok) scenario = start ? 'recording' : 'normal';
        _simResults.add({
          'id': command.id,
          'action': command.action,
          'ok': ok,
          'code': ok ? 'ok' : 'sd_error',
          'state': start && ok ? 'RECORDING' : 'IDLE',
          'current_take': 13,
          'path': '/demo/no-hardware/000013',
          'last_error': ok ? null : '模拟 SD 未挂载',
        });
        if (_simResults.length > 8) _simResults.removeAt(0);
        _emitSimulated();
      } else {
        final inFlight = _customSelectInFlight;
        if (inFlight != null) {
          try {
            await inFlight;
          } catch (_) {}
          if (!identical(pendingCommand, command)) return;
        }
        final packet = command.customDeviceMask != null
            ? encodeCustomControlCommand(
                command.action,
                bytes,
                deviceMask: command.customDeviceMask!,
                flags: command.customFlags ?? 0,
                catalogRev: command.customCatalogRev ?? 0,
              )
            : encodeControlCommand(
                command.action,
                bytes,
                profile: command.profile,
              );
        await _transport.writeControl(packet);
        if (command.action == 'start' &&
            command.customDeviceMask != null &&
            identical(pendingCommand, command)) {
          _lastSyncedCustomSignature =
              '${command.customDeviceMask}:${command.customFlags ?? 0}:${command.customCatalogRev ?? 0}';
          _customSelectionDirty = false;
        }
        // ATT success intentionally leaves the command pending.
      }
    } catch (error) {
      if (!identical(pendingCommand, command)) return;
      if (error is UnsupportedControlException) {
        _controlUnavailable = true;
        _finishCommand(
          command,
          ok: false,
          code: 'unsupported',
          message: '$error；未发送指令',
        );
      } else if (error is RecordingPairingRequiredException ||
          error is RecordingPairingCheckException) {
        _finishCommand(
          command,
          ok: false,
          code: error is RecordingPairingRequiredException
              ? 'pair_required'
              : 'pair_check_failed',
          message: '$error',
        );
      } else {
        _finishCommand(
          command,
          code: 'write_failed',
          message:
              'BLE 写入失败：执行结果未知，不自动重发；请检查实际状态、附近设备权限和板端服务。新版公开控制无需系统配对或板端授权；若仍出现加密/授权错误，请确认板端已更新为公开控制版本。原始错误：$error',
        );
      }
    }
  }

  void _finishCommand(
    PendingRecordingCommand command, {
    required String message,
    bool? ok,
    String? code,
    Map<String, dynamic> report = const {},
  }) {
    if (!identical(pendingCommand, command)) return;
    command.deadline?.cancel();
    pendingCommand = null;
    commandResult = RecordingCommandResult(
      id: command.id,
      action: command.action,
      message: message,
      ok: ok,
      code: code,
      report: report,
    );
    if (!command.done.isCompleted) command.done.complete();
    _changed();
  }

  void _cancelCommand(String reason) {
    final command = pendingCommand;
    if (command != null) {
      _finishCommand(
        command,
        code: 'cancelled',
        message:
            '$reason：执行结果未知，不自动重发；请检查实际${command.action == 'baseline' ? '基线保存' : '录制'}状态。新版公开控制无需系统配对或板端授权，重新连接不会自动重发指令。',
      );
    }
  }

  void _acceptCommandResult(BoardStatus record) {
    final command = pendingCommand;
    final rawControl = record.raw['control'];
    if (command == null ||
        rawControl is! Map ||
        rawControl['version'] is! int ||
        rawControl['version'] != 1 ||
        rawControl['results'] is! List) {
      return;
    }
    for (final item in (rawControl['results'] as List).reversed.take(8)) {
      if (item is! Map ||
          item['id'] != command.id ||
          item['action'] != command.action ||
          item['ok'] is! bool) {
        continue;
      }
      final ok = item['ok'] == true;
      final code = item['code']?.toString() ?? (ok ? 'ok' : 'failed');
      // Capture completion and saved flags are not commit acknowledgements.
      // Only the matching explicit baseline_saved result confirms persistence.
      if (command.action == 'baseline' && ok && code != 'baseline_saved') {
        continue;
      }
      final report = Map<String, dynamic>.unmodifiable(
        Map<String, dynamic>.from(item),
      );
      final reason = item['last_error']?.toString().trim() ?? '';
      final details = !ok && reason.isNotEmpty ? ' · $reason' : '';
      _finishCommand(
        command,
        ok: ok,
        code: code,
        report: report,
        message: command.action == 'baseline'
            ? '触觉基线${ok ? '已保存' : '采集失败'} · ${baselineResultExplanation(code)}（$code）'
            : code == 'accepted' || code == 'cancelling'
            ? '板端已受理${command.action == 'start' ? '开始' : '停止'}请求；以实际状态 ${record.state} 和最终录制结果为准'
            : '${simulated ? '离线演示（无硬件）：' : ''}${command.action == 'start' ? '开始' : '停止'}录制${ok ? '已由板端确认' : '失败'} · ${recordingResultExplanation(code)}（$code）$details；实际状态 ${record.state}',
      );
      return;
    }
  }

  void _changed() {
    if (!connected || !statusFresh) _recordingElapsed.freeze();
    // 蓝牙正在拉取大尺寸预览图时，状态通知可能短暂延迟超过 3 秒；
    // 在 10 秒断链阈值内允许传输继续完成，不误杀正在进行中的预览。
    final freshForTools =
        statusFresh ||
        (tools.busy &&
            lastReceived != null &&
            DateTime.now().difference(lastReceived!) <
                const Duration(seconds: 10));
    tools.synchronize(
      permitted:
          connected &&
          freshForTools &&
          !simulated &&
          !_fixture &&
          !commandPending &&
          const ['READY', 'IDLE', 'COMPLETE'].contains(status?.state),
      available: status?.raw['extensions_version'] == 1,
      legacyPreviewAvailable: controlReport['legacy_preview'] == true,
      board: selected?.id,
      root: sessionReport['output_root']?.toString() ?? '',
    );
    if (!_disposed) notifyListeners();
  }

  void _event(String value) {
    if (_disposed) return;
    message = value;
    events.insert(
      0,
      '${DateTime.now().toIso8601String().substring(11, 19)}  $value',
    );
    if (events.length > 200) events.removeRange(200, events.length);
    _changed();
  }

  bool _valid(int token) =>
      !_disposed && !_modeChanging && _wanted && token == _generation;

  // Cancellation completes normally; no abandoned completeError futures.
  void _cancelAttempt() {
    final cancel = _attemptCancelled;
    _attemptCancelled = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    final first = _firstRecord;
    _firstRecord = null;
    if (first != null && !first.isCompleted) first.complete();
    _activeAttempt = null;
    _acceptNotifications = false;
  }

  void _cancelRetry() {
    ++_retryGeneration;
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  // Every attempt waits for earlier disconnects. Cleanup errors cannot poison
  // the queue or skip later shutdown work.
  Future<void> _queueDisconnect() {
    final task = _cleanup.then((_) async {
      try {
        await _transport.disconnect();
      } catch (error) {
        _event('清理连接：$error');
      }
    });
    _cleanup = task;
    return task;
  }

  Future<void> _setting(Future<void> Function() action) {
    final task = _settings.then((_) => action());
    _settings = task.catchError((Object error) {
      _event('设置操作失败：$error');
    });
    return _settings;
  }

  Future<void> setSimulated(bool value) {
    if (_disposed || (!_modeChanging && simulated == value)) {
      return Future<void>.value();
    }
    final token = ++_modeGeneration;
    _modeChanging = true;
    ++_logGeneration;
    _logWanted = false;
    logging = false;
    // Invalidate network work synchronously, before entering the settings queue.
    final disconnected = disconnect();
    final stopped = stopScan();
    return _setting(() async {
      await disconnected;
      await stopped;
      await _log.stop();
      if (_disposed || token != _modeGeneration) return;
      simulated = value;
      selected = null;
      devices.clear();
      status = null;
      lastReceived = null;
      _lastSeq = null;
      _reassembler.reset();
      _controlUnavailable = false;
      _simResults.clear();
      _modeChanging = false;
      _event(value ? '离线模拟已开启：以下数据不是板子实测' : '真实 BLE 模式：请扫描并连接设备');
    }).whenComplete(() {
      if (!_disposed && token == _modeGeneration) {
        _modeChanging = false;
        _changed();
      }
    });
  }

  Future<void> scan() async {
    if (_disposed || _modeChanging || scanning || connected) {
      return;
    }
    if (connecting) {
      await disconnect();
      if (_disposed || _modeChanging || scanning || connected) return;
    }
    if (!simulated) {
      final now = _scanNow();
      _scanStarts.removeWhere(
        (start) => now.difference(start) > const Duration(seconds: 30),
      );
      if (_scanStarts.length >= 5) {
        final wait =
            const Duration(seconds: 30) - now.difference(_scanStarts.first);
        _event('扫描请求过密，请 ${wait.inSeconds + 1} 秒后再试');
        return;
      }
      _scanStarts.add(now);
    }
    final token = ++_scanGeneration;
    scanning = true; // Claim ownership before permissions/prepare await.
    devices.clear();
    _lastSeen.clear();
    _seenBeforeThisScan = Set<String>.of(_everSeen);
    _scanStartedAt = _scanNow();
    _changed();
    bool current() =>
        !_disposed && !_modeChanging && scanning && token == _scanGeneration;
    try {
      if (simulated) {
        devices.add(
          const NearbyDevice(
            id: 'SIM-RV1126',
            name: 'rv1126_test（模拟）',
            rssi: -58,
            target: true,
          ),
        );
        devices.add(
          const NearbyDevice(
            id: 'SIM-OTHER',
            name: '其他 BLE 设备（模拟）',
            rssi: -76,
            target: false,
          ),
        );
        _event('发现 1 台模拟 RV1126，点击连接');
      } else {
        await _transport.prepare();
        if (!current()) return;
        _scanSub = _transport.scan().listen(
          (d) {
            if (!current()) return;
            final now = _scanNow();
            if (!_lastSeen.containsKey(d.id) &&
                _seenBeforeThisScan.contains(d.id) &&
                now.difference(_scanStartedAt) < _scanReplayWindow) {
              return;
            }
            _everSeen.add(d.id);
            _lastSeen[d.id] = now;
            final index = devices.indexWhere((v) => v.id == d.id);
            if (index >= 0) {
              final old = devices[index];
              devices[index] = NearbyDevice(
                id: d.id,
                name: d.name == '未命名设备' ? old.name : d.name,
                rssi: d.rssi,
                target: old.target || d.target,
              );
            } else if (devices.length < 200) {
              devices.add(d);
            }
            devices.sort(
              (a, b) => a.target == b.target
                  ? b.rssi.compareTo(a.rssi)
                  : (a.target ? -1 : 1),
            );
            _changed();
          },
          onError: (Object error) {
            if (!current()) return;
            unawaited(stopScan());
            _event('扫描失败：$error');
          },
          onDone: () {
            if (current()) unawaited(stopScan());
          },
        );
        _event('正在扫描附近设备（${scanDuration.inSeconds} 秒）');
        _scanPrune = Timer.periodic(const Duration(seconds: 2), (_) {
          if (!current()) return;
          final cutoff = _scanNow().subtract(_staleAfter);
          final before = devices.length;
          devices.removeWhere(
            (d) => (_lastSeen[d.id] ?? _scanNow()).isBefore(cutoff),
          );
          if (devices.length != before) _changed();
        });
      }
      if (!current()) return;
      _scanTimer = Timer(scanDuration, () {
        if (!current()) return;
        unawaited(stopScan());
        _event(
          devices.isEmpty
              ? '未发现设备；检查板子广播、蓝牙与权限，可再次扫描'
              : '扫描结束，发现 ${devices.length} 台设备',
        );
      });
    } catch (error) {
      if (!current()) return;
      await stopScan();
      _event('无法扫描：$error');
    }
    _changed();
  }

  Future<void> stopScan() async {
    ++_scanGeneration;
    scanning = false;
    _scanTimer?.cancel();
    _scanTimer = null;
    _scanPrune?.cancel();
    _scanPrune = null;
    final subscription = _scanSub;
    _scanSub = null; // Never clear a newer subscription after await.
    _changed();
    try {
      await subscription?.cancel();
    } catch (error) {
      _event('停止扫描失败：$error');
    }
  }

  Future<void> connect(NearbyDevice device) async {
    if (_disposed || _modeChanging || connecting || connected) return;
    _cancelRetry();
    _cancelAttempt();
    _consecutiveConnectFailures = 0;
    final token = ++_generation;
    final wasScanning = scanning;
    selected = device;
    _wanted = true;
    connecting = true; // Blocks duplicate taps during scan cancellation.
    _changed();
    await stopScan();
    if (wasScanning && !simulated && postScanDelay > Duration.zero) {
      await Future<void>.delayed(postScanDelay);
    }
    if (!_valid(token)) return;
    await _attempt(token);
  }

  /// Re-scan briefly by exact device name after a failed connect attempt so
  /// boards whose BLE MAC changed on reboot (e.g. Seekwave without eFuse MAC)
  /// are rediscovered automatically without looping forever on the stale MAC.
  Future<NearbyDevice?> _rediscoverByName(
    int token,
    NearbyDevice target,
    Completer<void> cancel,
  ) async {
    final now = _scanNow();
    _scanStarts.removeWhere(
      (start) => now.difference(start) > const Duration(seconds: 30),
    );
    // Reserve 1 of Android's 5 scans / 30s quota for manual user scans.
    if (_scanStarts.length >= 4) return null;
    _scanStarts.add(now);

    phase = '重扫设备';
    _event('按名称重扫 ${target.name}（检测地址是否变更）…');
    final found = Completer<NearbyDevice?>();
    StreamSubscription<NearbyDevice>? sub;
    Timer? timer;
    try {
      sub = _transport.scan().listen(
        (d) {
          if (!_valid(token) || found.isCompleted) return;
          if (d.name == target.name && d.id.isNotEmpty) {
            found.complete(d);
          }
        },
        onError: (Object _) {
          if (!found.isCompleted) found.complete(null);
        },
        onDone: () {
          if (!found.isCompleted) found.complete(null);
        },
      );
      timer = Timer(reconnectScanDuration, () {
        if (!found.isCompleted) found.complete(null);
      });
      return await Future.any<NearbyDevice?>([
        found.future,
        cancel.future.then<NearbyDevice?>((_) => null),
      ]);
    } finally {
      timer?.cancel();
      try {
        await sub?.cancel();
      } catch (_) {}
    }
  }

  Future<void> _attempt(int token) async {
    if (!_valid(token) || _activeAttempt == token) return;
    _activeAttempt = token;
    final cancel = Completer<void>();
    _attemptCancelled = cancel;
    Future<void> wait(Future<void> operation) =>
        Future.any<void>([operation, cancel.future]);
    connecting = true;
    connected = false;
    phase = '连接中';
    lastReceived = null;
    _lastSeq = null;
    _controlUnavailable = false;
    _reassembler.reset();
    _event('连接 ${selected!.name} …');
    try {
      await wait(_cleanup);
      if (!_valid(token)) return;
      if (simulated) {
        if (!selected!.target) throw StateError('模拟设备不包含 RV1126 GATT 服务');
        connected = true;
        connecting = false;
        phase = '模拟已连接';
        _acceptNotifications = true;
        _simTimer?.cancel();
        _simTimer = Timer.periodic(simulationInterval, (_) => _emitSimulated());
        _emitSimulated();
        _event('模拟状态流已启动，分片与解析使用真实协议');
      } else {
        await wait(_transport.prepare());
        if (!_valid(token)) return;
        if (_consecutiveConnectFailures >= 1 &&
            selected != null &&
            selected!.name.isNotEmpty &&
            selected!.name != '未命名设备' &&
            reconnectScanDuration > Duration.zero) {
          final refreshed = await _rediscoverByName(token, selected!, cancel);
          if (!_valid(token)) return;
          if (refreshed != null) {
            if (refreshed.id != selected!.id) {
              _event('检测到 ${refreshed.name} 地址已变更（${selected!.id} -> ${refreshed.id}），切换重连');
            }
            selected = refreshed;
          }
          if (postScanDelay > Duration.zero) {
            await wait(Future<void>.delayed(postScanDelay));
            if (!_valid(token)) return;
          }
          phase = '连接中';
          _changed();
        }
        final first = Completer<void>();
        _firstRecord = first;
        _acceptNotifications = true;
        await wait(_transport.connect(selected!.id));
        if (!_valid(token)) return;
        phase = '等待状态';
        _changed();
        await wait(first.future.timeout(firstRecordTimeout));
        if (!_valid(token)) return;
        _consecutiveConnectFailures = 0;
        connected = true;
        connecting = false;
        phase = '已连接';
        _event('EVENT 通知订阅成功，状态已接收');
      }
    } catch (error) {
      if (!simulated) _consecutiveConnectFailures++;
      if (_valid(token)) _lost('连接失败：$error');
    } finally {
      if (_activeAttempt == token) {
        _activeAttempt = null;
        _attemptCancelled = null;
        _firstRecord = null;
      }
    }
    _changed();
  }

  void _emitSimulated() {
    if (!connected || !simulated || _disposed) return;
    final record = sampleStatus(++_simSeq, scenario: scenario);
    record['control'] = {
      'supported': true,
      'version': 1,
      'glove_init': sampleGloveInit(scenario: scenario),
      'current_take': scenario == 'recording' ? 13 : null,
      'path': scenario == 'recording' ? '/demo/no-hardware/000013' : null,
      'last_error': null,
      'results': List.of(_simResults),
    };
    for (final frame in encodeFrames(record, _simSeq)) {
      _feed(frame);
    }
  }

  void _feed(List<int> bytes) {
    if (!_wanted ||
        _disposed ||
        _modeChanging ||
        !_acceptNotifications ||
        (!connected && !connecting)) {
      return;
    }
    final blob = _reassembler.feed(bytes);
    if (blob == null) return;
    try {
      final value = jsonDecode(utf8.decode(blob));
      if (value is! Map<String, dynamic>) {
        throw const FormatException('状态必须是 JSON 对象');
      }
      // 命令确认是独立事件。只完成匹配 ID 的请求，不覆盖三角色的真实状态，
      // 也不推进状态序号；否则短确认会把界面错误重置为“未知”。
      if (isBoardName(value['device']) && value['kind'] == 'control_ack') {
        _acceptCommandResult(
          BoardStatus.fromJson({
            ...?status?.raw,
            'device': value['device'],
            'control': value['control'],
          }),
        );
        _changed();
        return;
      }
      if (!isBoardName(value['device']) || value['seq'] is! int) {
        throw const FormatException('不是 RV1126 状态对象或缺少 seq');
      }
      final record = BoardStatus.fromJson(value);
      final seq = record.seq;
      if (seq != null && seq == _lastSeq) return;
      // A delayed snapshot must not confirm a pending command or roll its
      // actual state backwards. Sequence resets without a pending command keep
      // the existing board-reboot behavior.
      if (pendingCommand != null &&
          seq != null &&
          _lastSeq != null &&
          seq < _lastSeq!) {
        return;
      }
      // 常驻服务允许合并中间快照。只在前后两条均为旧监控消息时计算序号缺口，
      // 避免把正常的版本跳跃或协议切换误报为蓝牙丢消息。
      // 重复快照过滤、状态更新及分片异常/超时计数仍按原规则处理。
      if (!record.usesSnapshotSequence &&
          status?.usesSnapshotSequence != true &&
          seq != null &&
          _lastSeq != null &&
          seq > _lastSeq! + 1) {
        final lost = seq - _lastSeq! - 1;
        missing += lost;
        _event('检测到 $lost 条状态消息序号缺口');
      }
      _lastSeq = seq;
      final previousSpaceNotice = status?.sdSpaceNotice;
      status = record;
      _syncProfileChoiceForCategory();
      _syncCustomSelection();
      _recordingElapsed.update(
        record.raw['runtime_version'] == 1 ? record.raw : controlReport,
        record.state,
      );
      // 仅空间等级变化时记一次事件；持续低空间使用常驻提示，避免每条状态都刷日志。
      if (record.sdSpaceNotice.isNotEmpty &&
          record.sdSpaceNotice != previousSpaceNotice) {
        _event(record.sdSpaceNotice);
      }
      lastReceived = DateTime.now();
      records++;
      _acceptCommandResult(record);
      final first = _firstRecord;
      if (first != null && !first.isCompleted) first.complete();
      if (logging) {
        final logToken = _logGeneration;
        unawaited(
          _log.append(record, lastReceived!, simulated).catchError((
            Object error,
          ) {
            if (_disposed || logToken != _logGeneration) return;
            logging = false;
            _logWanted = false;
            ++_logGeneration;
            _event('日志写入失败，已停止记录：$error');
          }),
        );
      }
      _changed();
    } catch (error) {
      _event('无效状态 JSON：$error');
    }
  }

  Duration _nextRetryDelay() {
    if (_consecutiveConnectFailures <= 2) return retryDelay;
    final shift = (_consecutiveConnectFailures - 2).clamp(0, 3);
    final scaledMs = retryDelay.inMilliseconds * (1 << shift);
    const maxBackoffMs = 15000;
    final capMs = retryDelay.inMilliseconds > maxBackoffMs
        ? retryDelay.inMilliseconds
        : maxBackoffMs;
    return Duration(milliseconds: scaledMs > capMs ? capMs : scaledMs);
  }

  void _scheduleRetry(int token) {
    _cancelRetry();
    final retry = _retryGeneration;
    unawaited(
      _cleanup.then((_) {
        if (!_valid(token) ||
            !autoReconnect ||
            retry != _retryGeneration ||
            connecting ||
            connected) {
          return;
        }
        _retryTimer = Timer(_nextRetryDelay(), () {
          _retryTimer = null;
          if (_valid(token) &&
              autoReconnect &&
              retry == _retryGeneration &&
              !connected &&
              !connecting) {
            reconnects++;
            unawaited(_attempt(token));
          }
        });
      }),
    );
  }

  void _lost(String reason) {
    if (!_wanted || _disposed || (!connected && !connecting)) return;
    final gone = selected;
    if (gone != null) {
      devices.removeWhere((d) => d.id == gone.id);
      _lastSeen.remove(gone.id);
      _everSeen.add(gone.id);
    }
    connected = false;
    connecting = false;
    _recordingElapsed.freeze();
    _cancelCustomSelectionSync(clearSynced: true);
    tools.cancel('蓝牙已断开，旧结果已丢弃');
    _cancelCommand('BLE 链路中断');
    ++_generation;
    _cancelAttempt();
    connected = false;
    connecting = false;
    _recordingElapsed.freeze();
    tools.cancel('蓝牙已断开，旧结果已丢弃');
    _simTimer?.cancel();
    _simTimer = null;
    _reassembler.reset();
    phase = autoReconnect ? '等待重连' : '已断开';
    _event(reason);
    _cancelRetry();
    if (!simulated) unawaited(_queueDisconnect());
    if (autoReconnect) _scheduleRetry(_generation);
  }

  Future<void> disconnect() async {
    _wanted = false;
    _consecutiveConnectFailures = 0;
    connected = false;
    connecting = false;
    _recordingElapsed.freeze();
    _cancelCustomSelectionSync(clearSynced: true);
    tools.cancel('蓝牙已断开，旧结果已丢弃');
    _cancelCommand(_modeChanging ? '模式切换' : '主动断开');
    final token = ++_generation;
    _cancelRetry();
    _cancelAttempt();
    _simTimer?.cancel();
    _simTimer = null;
    _reassembler.reset();
    connected = false;
    connecting = false;
    _recordingElapsed.freeze();
    tools.cancel('蓝牙已断开，旧结果已丢弃');
    final stopped = stopScan();
    _changed();
    await _queueDisconnect();
    await stopped;
    if (!_disposed && token == _generation) {
      phase = '未连接';
      _event('已主动断开，不会自动重连');
    }
  }

  void setAutoReconnect(bool value) {
    if (_disposed || autoReconnect == value) return;
    autoReconnect = value;
    if (!value) {
      _cancelRetry();
    } else if (_wanted && !connected && !connecting && selected != null) {
      _scheduleRetry(_generation);
    }
    _changed();
  }

  void setScenario(String value) {
    if (_disposed ||
        !['normal', 'missing', 'recording', 'unassigned'].contains(value)) {
      return;
    }
    scenario = value;
    if (simulated && connected) _emitSimulated();
    _changed();
  }

  void simulateDrop() {
    if (simulated && connected) _lost('模拟链路断开（测试自动重连）');
  }

  Future<void> setLogging(bool value) {
    if (_disposed || _modeChanging) return Future<void>.value();
    final token = ++_logGeneration;
    final source = simulated;
    _logWanted = value;
    if (!value) logging = false; // Stop ingestion before draining the queue.
    _changed();
    return _setting(() async {
      if (_disposed || token != _logGeneration) return;
      try {
        if (value && !logging) {
          await _log.start(source);
          if (_disposed ||
              _modeChanging ||
              token != _logGeneration ||
              !_logWanted) {
            await _log.stop();
            return;
          }
          logging = true;
        } else if (!value) {
          await _log.stop();
        }
        if (!_disposed && token == _logGeneration) {
          _event(value ? '开始记录 CSV + JSONL' : '状态记录已停止');
        }
      } catch (error) {
        if (!_disposed && token == _logGeneration) {
          logging = false;
          _logWanted = false;
          _event('日志操作失败：$error');
        }
      }
    });
  }

  Future<void> exportLogs() async {
    if (_disposed) return;
    try {
      await _log.export();
      _event('已打开系统分享，可保存 CSV 和 JSONL');
    } catch (error) {
      _event('无法导出：$error');
    }
  }

  Future<void> shutdown() {
    if (_shutdownFuture != null) return _shutdownFuture!;
    _disposed = true;
    _scanPrune?.cancel();
    _scanPrune = null;
    tools.dispose();
    _cancelCommand('应用关闭');
    _cancelCustomSelectionSync(clearSynced: true);
    _wanted = false;
    logging = false;
    _logWanted = false;
    ++_generation;
    ++_scanGeneration;
    ++_logGeneration;
    ++_modeGeneration;
    _cancelAttempt();
    _cancelRetry();
    connected = false;
    connecting = false;
    _recordingElapsed.freeze();
    tools.cancel('蓝牙已断开，旧结果已丢弃');
    scanning = false;
    _clock?.cancel();
    _scanTimer?.cancel();
    _simTimer?.cancel();
    final subscriptions = <StreamSubscription<dynamic>?>[
      _scanSub,
      _adapterSub,
      _disconnectSub,
      _notifySub,
    ];
    _scanSub = null;
    _adapterSub = null;
    _disconnectSub = null;
    _notifySub = null;
    // Cache one future so every caller awaits the same complete cleanup.
    return _shutdownFuture = () async {
      Future<void> safely(Future<void> Function() action) async {
        try {
          await action();
        } catch (_) {
          /* Continue releasing all owners. */
        }
      }

      for (final subscription in subscriptions) {
        if (subscription != null) await safely(subscription.cancel);
      }
      await safely(() async {
        await _settings;
        await _log.stop();
      });
      await safely(() async {
        await _cleanup;
      });
      await safely(_transport.dispose);
    }();
  }

  @override
  void dispose() {
    unawaited(shutdown());
    super.dispose();
  }
}
