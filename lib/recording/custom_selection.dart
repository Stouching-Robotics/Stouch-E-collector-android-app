// 文件职责（阅读导航）
// 定义板端可自由勾选的设备清单模型、同步模式与唯一同步源选择规则，以及组合校验逻辑。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

enum CustomSyncMode { hardware, software }

extension CustomSyncModeInfo on CustomSyncMode {
  int get wireBits => switch (this) {
    CustomSyncMode.hardware => 1,
    CustomSyncMode.software => 2,
  };

  String get label => switch (this) {
    CustomSyncMode.hardware => '硬件同步',
    CustomSyncMode.software => '软件同步',
  };
}

class SelectableDevice {
  const SelectableDevice({
    required this.index,
    required this.id,
    required this.type,
    required this.label,
    this.side = '',
    this.serial = '',
    this.ready = true,
    this.previewGroup = '',
    this.firmware = '',
    this.compatStatus = 'ok',
    this.compatReason = '',
    this.supportedVersions = '',
  });

  final int index;
  final String id;
  final String type; // ego_yctc | glove | fingertip | decxin | umi
  final String label;
  final String side;
  final String serial;
  final bool ready;
  final String previewGroup;
  final String firmware;
  final String compatStatus; // ok | legacy | unsupported
  final String compatReason;
  final String supportedVersions;

  bool get isUnsupported => compatStatus == 'unsupported';
  bool get isLegacy => compatStatus == 'legacy';

  static SelectableDevice? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final idx = raw['i'];
    final id = raw['id']?.toString() ?? '';
    final type = raw['t']?.toString() ?? '';
    final label = raw['l']?.toString() ?? '';
    if (idx is! int || idx < 0 || idx > 15 || id.isEmpty || type.isEmpty) {
      return null;
    }
    final cs = raw['cs']?.toString().trim() ?? '';
    return SelectableDevice(
      index: idx,
      id: id,
      type: type,
      label: label.isEmpty ? id : label,
      side: raw['s']?.toString() ?? '',
      serial: raw['sn']?.toString() ?? '',
      ready: raw['r'] != false && cs != 'unsupported',
      previewGroup: raw['pg']?.toString() ?? '',
      firmware: raw['fw']?.toString().trim() ?? '',
      compatStatus: cs.isEmpty ? 'ok' : cs,
      compatReason: raw['cr']?.toString().trim() ?? '',
      supportedVersions: raw['sv']?.toString().trim() ?? '',
    );
  }
}

/// 返回当前已勾选设备中可担任全系统唯一主同步源的候选设备。
/// 规则：勾选了独立 Ego 时以 Ego 为候选；未勾独立 Ego 且仅单只 UMI 夹爪时以其内置双目为候选。
List<SelectableDevice> syncSourceCandidates(List<SelectableDevice> selected) {
  final egos = selected.where((d) => d.type == 'ego_yctc').toList();
  if (egos.isNotEmpty) return egos;
  final umis = selected.where((d) => d.type == 'umi').toList();
  if (umis.length == 1) return umis;
  return const [];
}

/// 面向操作员展示的同步源设备名称（直接显示真实设备，不再使用「自动匹配」等模糊术语）。
String syncSourceDisplayName(SelectableDevice device) {
  if (device.type == 'umi') {
    return '${device.label}（内置双目）';
  }
  final sn = device.serial.trim();
  if (sn.isNotEmpty) {
    final tail = sn.length > 4 ? sn.substring(sn.length - 4) : sn;
    return '${device.label} ($tail)';
  }
  return device.label;
}

class CustomSelectionValidation {
  const CustomSelectionValidation({
    required this.valid,
    required this.mask,
    required this.flags,
    required this.summary,
    required this.selectedCount,
    this.syncSource,
    this.syncSourceOptions = const [],
    this.syncHint,
    this.error,
    this.legacyWarnings = const [],
  });

  final bool valid;
  final int mask;
  final int flags;
  final String summary;
  final int selectedCount;
  final SelectableDevice? syncSource;
  final List<SelectableDevice> syncSourceOptions;
  final String? syncHint;
  final String? error;
  final List<String> legacyWarnings;
}

/// 将同步模式与唯一主同步源设备索引编码进 CONTROL v3 的 1 字节 flags：
/// - bits 0..1: syncMode (1=硬件同步, 2=软件同步)
/// - bits 2..3: sourceMode (0=无显式同步源, 2=显式指定设备索引)
/// - bits 4..7: sourceDevice.index (0..15)
int encodeCustomSelectionFlags({
  required CustomSyncMode syncMode,
  SelectableDevice? sourceDevice,
}) {
  final syncBits = syncMode.wireBits & 0x03;
  if (sourceDevice == null) {
    return syncBits;
  }
  final idxBits = (sourceDevice.index & 0x0F) << 4;
  return syncBits | (2 << 2) | idxBits;
}

CustomSelectionValidation validateCustomSelection({
  required List<SelectableDevice> devices,
  required Set<String> selectedIds,
  required CustomSyncMode syncMode,
  String? sourceDeviceId,
}) {
  final selected = devices.where((d) => selectedIds.contains(d.id)).toList();
  var mask = 0;
  for (final d in selected) {
    mask |= (1 << d.index);
  }
  final summary = selected.map((d) => d.label).join(' + ');
  final sourceOptions = syncSourceCandidates(selected);
  SelectableDevice? resolvedSource;
  if (sourceOptions.isNotEmpty) {
    if (sourceDeviceId != null) {
      for (final cand in sourceOptions) {
        if (cand.id == sourceDeviceId) {
          resolvedSource = cand;
          break;
        }
      }
    }
    resolvedSource ??= sourceOptions.first;
  }
  final flags = encodeCustomSelectionFlags(
    syncMode: selected.length == 1 && selected.single.type == 'decxin'
        ? CustomSyncMode.software
        : syncMode,
    sourceDevice: resolvedSource,
  );

  if (selected.isEmpty) {
    return CustomSelectionValidation(
      valid: false,
      mask: 0,
      flags: flags,
      summary: '',
      selectedCount: 0,
      error: '请至少勾选一个采集设备',
    );
  }

  final egos = selected.where((d) => d.type == 'ego_yctc').toList();
  final umis = selected.where((d) => d.type == 'umi').toList();
  final gloves = selected.where((d) => d.type == 'glove').toList();
  final fingers = selected.where((d) => d.type == 'fingertip').toList();
  final decxins = selected.where((d) => d.type == 'decxin').toList();

  if (egos.length > 1) {
    return CustomSelectionValidation(
      valid: false,
      mask: mask,
      flags: flags,
      summary: summary,
      selectedCount: selected.length,
      syncSource: resolvedSource,
      syncSourceOptions: sourceOptions,
      error: '单次录制不支持多台 Ego 同时录制，请只勾选 1 台 Ego',
    );
  }

  if (umis.length >= 2 && egos.isEmpty) {
    return CustomSelectionValidation(
      valid: false,
      mask: mask,
      flags: flags,
      summary: summary,
      selectedCount: selected.length,
      syncSource: resolvedSource,
      syncSourceOptions: sourceOptions,
      error: '多夹爪录制需要同时勾选 Ego 双目作为共享同步源',
    );
  }

  final moduleTypes = {
    for (final device in selected)
      if (device.type != 'ego_yctc') device.type,
  };
  final wristSystem =
      egos.isNotEmpty &&
      moduleTypes.length == 2 &&
      gloves.isNotEmpty &&
      decxins.isNotEmpty;
  if (moduleTypes.length > 1 && !wristSystem) {
    return CustomSelectionValidation(
      valid: false,
      mask: mask,
      flags: flags,
      summary: summary,
      selectedCount: selected.length,
      syncSource: resolvedSource,
      syncSourceOptions: sourceOptions,
      error: '当前设备组合不支持同时录制。选用不同类型的模块时，仅支持 Ego 双目＋手套＋腕部相机。',
    );
  }

  final unsupported = selected.where((d) => d.isUnsupported).toList();
  if (unsupported.isNotEmpty) {
    final bad = unsupported.first;
    final msg = bad.compatReason.isNotEmpty
        ? bad.compatReason
        : '${bad.label} 固件版本不支持${bad.firmware.isNotEmpty ? '（${bad.firmware}）' : ''}，禁止录制';
    return CustomSelectionValidation(
      valid: false,
      mask: mask,
      flags: flags,
      summary: summary,
      selectedCount: selected.length,
      syncSource: resolvedSource,
      syncSourceOptions: sourceOptions,
      error: msg,
    );
  }

  final notReady = selected.where((d) => !d.ready).toList();
  if (notReady.isNotEmpty) {
    return CustomSelectionValidation(
      valid: false,
      mask: mask,
      flags: flags,
      summary: summary,
      selectedCount: selected.length,
      syncSource: resolvedSource,
      syncSourceOptions: sourceOptions,
      error: '${notReady.first.label} 尚未就绪',
    );
  }

  String? syncHint;
  if (fingers.isNotEmpty && syncMode == CustomSyncMode.software) {
    syncHint = '提示：触觉指套依赖同步线脉冲对齐，建议保持同步线连接并选择硬件同步';
  } else if (gloves.isNotEmpty &&
      syncMode == CustomSyncMode.hardware &&
      (decxins.isNotEmpty || umis.isNotEmpty || fingers.isNotEmpty)) {
    syncHint = '注：数据手套无同步线接口，将自动走软件时钟同步，其余设备走硬件同步';
  } else if (gloves.isNotEmpty &&
      decxins.isEmpty &&
      umis.isEmpty &&
      fingers.isEmpty) {
    syncHint = '注：数据手套无同步线接口，始终按软件时钟同步';
  }

  final legacyWarnings = <String>[
    for (final d in selected)
      if (d.isLegacy)
        d.compatReason.isNotEmpty
            ? d.compatReason
            : '${d.label} 固件偏旧（${d.firmware}），建议升级',
  ];

  return CustomSelectionValidation(
    valid: true,
    mask: mask,
    flags: flags,
    summary: summary,
    selectedCount: selected.length,
    syncSource: resolvedSource,
    syncSourceOptions: sourceOptions,
    syncHint: syncHint,
    legacyWarnings: legacyWarnings,
  );
}
