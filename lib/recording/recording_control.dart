// 文件职责（阅读导航）
// 编码START/STOP/BASELINE/SELECT与套装参数，并定义命令结果状态。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'dart:async';

/// CONTROL v1: [version, operation, eight opaque random bytes].
const controlUuid = '12345678-1234-5678-1234-56789abcdef4';

/// One shared wire contract for START, STOP and ADC baseline capture.
const recordingProfileCodes = {
  'grippers': 1,
  'grippers_ego': 2,
  'ego': 3,
  'ego_glove': 5,
  'ego_finger': 6,
  'ego_glove_wrist': 7,
  'ego_wrist': 8,
  'gloves': 3,
  'gloves_ego': 4,
};

bool isValidControlPacket(List<int> value) {
  if (value.any((byte) => byte < 0 || byte > 255)) return false;
  if (value.length == 10) {
    return value[0] == 1 && const [1, 2, 3].contains(value[1]);
  }
  if (value.length == 14) {
    return value[0] == 3 && (value[1] == 1 || value[1] == 4);
  }
  return value.length == 11 &&
      value[0] == 2 &&
      (value[1] == 1 ||
           value[1] == 4) &&
      recordingProfileCodes.containsValue(value[10]);
}

/// v3 支持自由勾选设备位图 + 同步参数 + 设备清单版本号（单包 14 字节）。
List<int> encodeCustomControlCommand(
  String action,
  List<int> id, {
  required int deviceMask,
  required int flags,
  required int catalogRev,
}) {
  final operation = switch (action) {
    'start' => 1,
    'select' => 4,
    _ => throw ArgumentError.value(action, 'action'),
  };
  if (id.length != 8 || id.any((byte) => byte < 0 || byte > 255)) {
    throw ArgumentError.value(id, 'id', 'CONTROL ID must be eight bytes');
  }
  if (deviceMask < 0 || deviceMask > 65535) {
    throw ArgumentError.value(deviceMask, 'deviceMask');
  }
  if (flags < 0 || flags > 255) {
    throw ArgumentError.value(flags, 'flags');
  }
  if (catalogRev < 0 || catalogRev > 255) {
    throw ArgumentError.value(catalogRev, 'catalogRev');
  }
  return [
    3,
    operation,
    ...id,
    deviceMask & 0xFF,
    (deviceMask >> 8) & 0xFF,
    flags & 0xFF,
    catalogRev & 0xFF,
  ];
}

/// v2仅给开始/选择组合增加一字节；停止仍使用v1，兼容已有服务。
List<int> encodeControlCommand(String action, List<int> id, {String? profile}) {
  final operation = switch (action) {
    'start' => 1,
    'stop' => 2,
    'baseline' => 3,
    'select' => 4,
    _ => throw ArgumentError.value(action, 'action'),
  };
  if (id.length != 8 || id.any((byte) => byte < 0 || byte > 255)) {
    throw ArgumentError.value(id, 'id', 'CONTROL ID must be eight bytes');
  }
  if (profile != null) {
    final code = recordingProfileCodes[profile];
    if (code == null || !['start', 'select'].contains(action)) {
      throw ArgumentError('无效录制组合');
    }
    return [2, operation, ...id, code];
  }
  if (action == 'select') throw ArgumentError('选择组合必须指定profile');
  return [1, operation, ...id];
}

/// Thrown only when discovery proves that no write was attempted.
class UnsupportedControlException implements Exception {
  const UnsupportedControlException();
  @override
  String toString() => '旧板端不支持录制控制（未发现可响应写入的 CONTROL）';
}

/// Preserve the machine-readable code alongside actionable Chinese feedback.
String recordingResultExplanation(String code) =>
    const {
      'ok': '采集进程已确认执行',
      'started': '采集进程已开始录制',
      'stopped': '文件收尾完成，采集进程已停止录制',
      'already_recording': '采集进程已在录制，没有创建重复录制',
      'already_stopped': '采集进程已停止，没有重复执行停止',
      'busy': '板端忙碌（正在初始化/收尾），稍后重新点击',
      'sd_full': 'SD卡空间用尽，无法录制',
      'sd_unmounted': 'SD 卡未挂载，无法录制',
      'sd_error': 'SD 存储异常，请检查挂载、剩余空间和写入权限',
      'devices_not_ready': '板端拒绝开始：当前所选录制组合的设备未就绪，请检查设备连接和初始化状态',
      'catalog_changed': '板端设备清单已变化，请确认勾选项后重新开始',
      'invalid_selection': '所选设备组合不合法，请重新勾选',
      'device_unavailable': '所选设备暂不可用，请检查设备连接',
      'start_failed': '板端开始录制失败，请检查采集进程和设备状态',
      'flush_error': '停止时写盘失败，请检查 SD 和已保存的录制文件',
      'stop_failed': '板端停止录制失败，请检查实际状态与板端错误',
      'unavailable': '板端采集控制不可用，请检查采集进程',
      'timeout': '板端等待采集确认超时；执行结果未知，不自动重发，请检查实际状态',
      'denied': '板端拒绝控制，请检查系统蓝牙配对和板端授权',
      'unsupported': '板端不支持此录制指令，请检查协议版本',
      'bad_command': '板端拒绝无效指令，请检查控制协议',
    }[code] ??
    '板端返回录制执行结果，请检查实际状态与板端错误';

class PendingRecordingCommand {
  PendingRecordingCommand(
    this.id,
    this.action, {
    this.profile,
    this.customDeviceMask,
    this.customFlags,
    this.customCatalogRev,
  });
  final String? profile;
  final int? customDeviceMask;
  final int? customFlags;
  final int? customCatalogRev;
  final String id, action;
  final done = Completer<void>();
  Timer? deadline;
}

/// A result is accepted only for the active command; status.state, not this
/// snapshot's state, remains authoritative for enabling subsequent commands.
class RecordingCommandResult {
  RecordingCommandResult({
    required this.id,
    required this.action,
    required this.message,
    this.ok,
    this.code,
    this.report = const {},
  });
  final String id, action, message;
  final bool? ok; // null means execution outcome is unknown.
  final String? code;
  final Map<String, dynamic> report;
}
