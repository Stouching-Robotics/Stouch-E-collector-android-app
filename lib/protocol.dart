// 文件职责（阅读导航）
// 解析状态模型并重组EVENT分片，保留板端权威事实。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

/// Pure Dart wire protocol and board-status model (no Flutter/BLE dependencies).
library;

import 'dart:convert';
import 'device_roles.dart';

const boardName = 'rv1126_test';
bool isBoardName(Object? name) =>
    name is String &&
    RegExp(
      r'^(stouch-conllect-|rv1126|ego_)[a-z0-9_-]*$',
      caseSensitive: false,
    ).hasMatch(name);
const serviceUuid = '12345678-1234-5678-1234-56789abcdef0';
const statusUuid = '12345678-1234-5678-1234-56789abcdef1';
const eventUuid = '12345678-1234-5678-1234-56789abcdef2';
const infoUuid = '12345678-1234-5678-1234-56789abcdef3';

/// Reassembles EVENT notifications: flags, uint8 id, index, count, payload.
///
/// Only index zero seeds a message. Afterwards its remaining fragments may
/// arrive in any order. One message is retained, bounded by frame count, frame
/// size, total bytes, and absolute age (duplicates cannot keep it alive).
/// Identical duplicates are harmless; conflicting duplicates or counts discard
/// the active message. IDs are equality tokens, NOT monotonic sequence numbers,
/// so 255 -> 0 and reuse after completion work naturally.
///
/// [frames] counts all feed calls. [bad] counts rejected notifications, including
/// orphan fragments. [dropped] counts discarded incomplete messages, not orphan
/// frames. Successful completion and explicit [reset] do not count as drops.
/// Counters are cumulative; [reset] clears only assembly state.
/// Decode UTF-8/JSON only on a non-null feed result, never per fragment.
class FrameReassembler {
  FrameReassembler({
    this.timeout = const Duration(seconds: 5),
    this.maxMessageBytes = 16384,
    this.maxFrameSize = 512,
    this.maxFrameCount = 255,
  }) {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Must be positive');
    }
    if (maxMessageBytes < 1) {
      throw ArgumentError.value(maxMessageBytes, 'maxMessageBytes');
    }
    if (maxFrameSize < 5 || maxFrameSize > 512) {
      throw ArgumentError.value(maxFrameSize, 'maxFrameSize', 'Must be 5..512');
    }
    if (maxFrameCount < 1 || maxFrameCount > 255) {
      throw ArgumentError.value(
        maxFrameCount,
        'maxFrameCount',
        'Must be 1..255',
      );
    }
  }

  final Duration timeout;
  final int maxMessageBytes;
  final int maxFrameSize;
  final int maxFrameCount;
  int frames = 0;
  int bad = 0;
  int dropped = 0;
  int? _id;
  int _count = 0;
  int _bytes = 0;
  DateTime? _started;
  final Map<int, List<int>> _parts = {};

  /// Clear partial state on disconnect; lifetime diagnostics are preserved.
  void reset() {
    _id = null;
    _count = 0;
    _bytes = 0;
    _started = null;
    _parts.clear();
  }

  void _drop() {
    if (_id != null) dropped++;
    reset();
  }

  /// Drop an incomplete message at or after its absolute deadline.
  /// A backwards wall-clock adjustment does not expire a fresh message.
  void expire({DateTime? now}) {
    final started = _started;
    if (started != null &&
        (now ?? DateTime.now()).difference(started) >= timeout) {
      _drop();
    }
  }

  List<int>? feed(List<int> data, {DateTime? now}) {
    frames++;
    final at = now ?? DateTime.now();
    expire(now: at);
    // Require at least one payload byte; an empty JSON message is not valid.
    if (data.length < 5 ||
        data.length > maxFrameSize ||
        data.any((byte) => byte < 0 || byte > 255)) {
      bad++;
      return null;
    }
    final flags = data[0];
    final id = data[1];
    final index = data[2];
    final count = data[3];
    final expectedFlags = (index == 0 ? 1 : 0) | (index == count - 1 ? 2 : 0);
    if (count == 0 ||
        count > maxFrameCount ||
        index >= count ||
        flags != expectedFlags) {
      bad++;
      // A malformed notification is not trusted enough to destroy another
      // valid assembly, even when its apparent id matches.
      return null;
    }

    if (index == 0 && _id != id) {
      _drop();
      _id = id;
      _count = count;
      _started = at;
    }
    if (_id != id) {
      bad++;
      return null;
    }
    if (_count != count) {
      bad++;
      _drop();
      return null;
    }

    final payload = data.sublist(4); // Own a copy: BLE buffers may be reused.
    final previous = _parts[index];
    if (previous != null) {
      if (!_sameBytes(previous, payload)) {
        bad++;
        _drop();
      }
      return null;
    }
    if (_bytes + payload.length > maxMessageBytes) {
      bad++;
      _drop();
      return null;
    }
    _parts[index] = payload;
    _bytes += payload.length;
    if (_parts.length != _count) return null;

    final result = <int>[];
    for (var i = 0; i < _count; i++) {
      result.addAll(_parts[i]!);
    }
    reset();
    return result;
  }
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

/// Encode fixtures using the board's exact notification layout.
/// [chunkSize] includes the four-byte header, so 20 means 16 payload bytes.
/// The board's eight-bit message id wraps; no UTF-8 decoding occurs here.
List<List<int>> encodeFrames(
  Map<String, dynamic> json,
  int messageId, {
  int chunkSize = 20,
}) {
  if (chunkSize < 5 || chunkSize > 512) {
    throw ArgumentError.value(chunkSize, 'chunkSize', 'Must be 5..512');
  }
  final bytes = utf8.encode(jsonEncode(json));
  final payloadSize = chunkSize - 4;
  final count = (bytes.length + payloadSize - 1) ~/ payloadSize;
  if (count > 255) {
    throw ArgumentError('JSON requires more than 255 notification frames');
  }
  return List<List<int>>.generate(count, (index) {
    final start = index * payloadSize;
    final end = start + payloadSize < bytes.length
        ? start + payloadSize
        : bytes.length;
    return <int>[
      (index == 0 ? 1 : 0) | (index == count - 1 ? 2 : 0),
      messageId & 0xff,
      index,
      count,
      ...bytes.sublist(start, end),
    ];
  }, growable: false);
}

Map<String, dynamic> _map(Object? value) {
  if (value is! Map) return const <String, dynamic>{};
  return Map<String, dynamic>.unmodifiable({
    for (final entry in value.entries)
      if (entry.key is String) entry.key as String: _freeze(entry.value),
  });
}

Object? _freeze(Object? value) {
  if (value is Map) return _map(value);
  if (value is List) return List<Object?>.unmodifiable(value.map(_freeze));
  return value;
}

/// Immutable, defensive view of a board JSON snapshot.
/// Missing/wrong-type sections become empty maps; connection flags require the
/// JSON boolean true (the strings "false"/"true" are not coerced).
/// [raw] retains the original JSON facts, including unassigned gloves and stale
/// SD capacity. [sd] suppresses capacity unless the card is positively mounted.
class BoardStatus {
  BoardStatus.fromJson(Map<String, dynamic> json) : raw = _map(json);

  final Map<String, dynamic> raw;
  int? get seq => raw['seq'] is int ? raw['seq'] as int : null;

  /// C++常驻服务的seq是状态快照版本，每200毫秒刷新一次。
  /// 蓝牙发送完整快照需要多个分片；发送期间会合并中间版本，版本跳跃是正常行为。
  /// 它不是设备序列号、视频帧号，也不是逐条发送的消息编号，不能用于推断丢包。
  /// 旧监控服务仍保留原有逐条消息的缺口统计；分片损坏由FrameReassembler单独检测。
  bool get usesSnapshotSequence =>
      raw['seq_kind'] == 'snapshot_revision' ||
      raw['runtime_version'] == 1 ||
      raw['state_source'] == 'unavailable';
  String get state =>
      raw['state'] is String && (raw['state'] as String).trim().isNotEmpty
      ? raw['state'] as String
      : 'unknown';
  // unavailable表示没有新鲜运行时快照，不能把兜底报文当作已完成设备检测。
  bool get deviceStatusUnavailable => raw['state_source'] == 'unavailable';
  bool get cleaningFailedStart =>
      state == 'FLUSHING' &&
      raw['runtime_version'] == 1 &&
      raw['started_monotonic_ns'] == 0;
  Map<String, dynamic> get sd {
    final values = _map(raw['sd']);
    if (values['mounted'] == true) return values;
    return Map<String, dynamic>.unmodifiable({
      for (final entry in values.entries)
        if (!const ['free_gb', 'total_gb', 'free_pct'].contains(entry.key))
          entry.key: entry.value,
    });
  }

  Map<String, dynamic> get camera => _map(raw['camera']);
  Map<String, dynamic> get devices => _map(raw['devices']);
  Map<String, dynamic> get ego => _map(roleFromStatus(raw, DeviceRole.ego));
  Map<String, dynamic> get gripper1 =>
      _map(roleFromStatus(raw, DeviceRole.gripper1));
  Map<String, dynamic> get gripper2 =>
      _map(roleFromStatus(raw, DeviceRole.gripper2));
  bool get egoConnected => ego['connected'] == true;
  bool get gripper1Connected => gripper1['connected'] == true;
  bool get gripper2Connected => gripper2['connected'] == true;
  bool get rolesReady => egoConnected && gripper1Connected && gripper2Connected;
  Map<String, dynamic> get gloves =>
      _map(roleFromStatus(raw, DeviceRole.gloves));
  // 旧接口保留原始 gloves 字段；新业务代码使用 gripper1/gripper2。
  Map<String, dynamic> get left => _map(gloves['left']);
  Map<String, dynamic> get right => _map(gloves['right']);
  Map<String, dynamic> get recordings => _map(raw['recordings']);
  bool get sdMounted => sd['mounted'] == true;

  /// 使用板端精确字节值；兼容旧版本仅有free_gb的状态，缺测时不伪造零空间。
  int? get sdFreeBytes {
    if (!sdMounted) return null;
    final bytes = sd['free_bytes'] ?? _map(raw['storage'])['free_bytes'];
    if (bytes is num && bytes.isFinite && bytes >= 0) return bytes.toInt();
    final gb = sd['free_gb'];
    return gb is num && gb.isFinite && gb >= 0
        ? (gb * 1024 * 1024 * 1024).round()
        : null;
  }

  bool get sdSpaceExhausted =>
      sdMounted &&
      (sd['exhausted'] == true ||
          (sdFreeBytes != null && sdFreeBytes! < 100 * 1024 * 1024));
  bool get sdSpaceLow =>
      sdMounted &&
      !sdSpaceExhausted &&
      (sd['low_space'] == true ||
          (sdFreeBytes != null && sdFreeBytes! < 1024 * 1024 * 1024));
  String get sdSpaceNotice => sdSpaceExhausted
      ? 'SD卡空间用尽，无法录制'
      : sdSpaceLow
      ? 'SD卡空间即将用尽，请及时清理'
      : '';

  String get sdFilesystem {
    final rawFs = sd['filesystem'] ?? sd['fstype'];
    return rawFs == null ? '' : rawFs.toString().trim();
  }

  bool get sdIsFat32 {
    if (!sdMounted) return false;
    if (sd['block_code']?.toString() == 'sd_fat32_unsupported') return true;
    final lower = sdFilesystem.toLowerCase();
    return lower == 'vfat' || lower == 'msdos' || lower == 'fat32';
  }

  bool get sdRecordingBlocked =>
      sdMounted && (sd['recording_allowed'] == false || sdIsFat32);

  String get sdBlockReason {
    final supplied = sd['block_reason']?.toString().trim() ?? '';
    if (supplied.isNotEmpty) return supplied;
    if (sdIsFat32) {
      return '当前 SD 卡为 FAT32 格式，禁止录制（单文件上限 4 GB，连续录制约 30 分钟会失败），请备份数据后格式化为 exFAT';
    }
    return sdRecordingBlocked ? '当前 SD 卡格式不支持录制，请检查卡格式' : '';
  }

  String get serviceVersion => raw['service_version']?.toString().trim() ?? '';
  String get sdkVersion => raw['sdk_version']?.toString().trim() ?? '';
  String get boardVersionSummary {
    if (serviceVersion.isNotEmpty && sdkVersion.isNotEmpty) {
      return '$serviceVersion (SDK $sdkVersion)';
    }
    if (serviceVersion.isNotEmpty) return serviceVersion;
    if (sdkVersion.isNotEmpty) return 'SDK $sdkVersion';
    return '';
  }

  bool get cameraConnected => camera['connected'] == true;
  bool get leftConnected => left['connected'] == true;
  bool get rightConnected => right['connected'] == true;
}

/// Display missing/null/empty values as an em dash without hiding false or zero.
String text(Map<String, dynamic> map, String key) {
  final value = map[key];
  return value == null || (value is String && value.trim().isEmpty)
      ? '—'
      : value.toString();
}

/// Exact ordered 29-column schema shared with the existing Python monitors.
const csvFields = <String>[
  'host_time',
  'board_ts',
  'seq',
  'uptime_s',
  'state',
  'soc_temp_c',
  'sd_mounted',
  'sd_device',
  'sd_free_gb',
  'sd_total_gb',
  'sd_free_pct',
  'camera_connected',
  'camera_serial',
  'camera_usb_serial',
  'camera_product',
  'camera_calibrated_at',
  'camera_baseline_m',
  'gloves_connected',
  'left_connected',
  'left_serial',
  'left_firmware',
  'left_tty',
  'right_connected',
  'right_serial',
  'right_firmware',
  'right_tty',
  'recordings_count',
  'recordings_latest',
  'bt_name',
];

/// UTC timestamp, millisecond precision, matching the Python SPP monitor.
String _hostTime(DateTime now) {
  final utc = now.toUtc();
  final iso = utc.toIso8601String();
  return '${iso.substring(0, iso.indexOf('.'))}.'
      '${utc.millisecond.toString().padLeft(3, '0')}Z';
}

Map<String, dynamic> flattenStatus(BoardStatus status, DateTime now) {
  final raw = status.raw;
  final sd = status.sd;
  final camera = status.camera;
  final gloves = status.gloves;
  final left = status.left;
  final right = status.right;
  final recordings = status.recordings;
  final bluetooth = _map(raw['bluetooth']);
  Object value(Map<String, dynamic> map, String key) => map[key] ?? '';
  return <String, dynamic>{
    'host_time': _hostTime(now),
    'board_ts': value(raw, 'ts'),
    'seq': status.seq ?? '',
    'uptime_s': value(raw, 'uptime_s'),
    'state': value(raw, 'state'),
    'soc_temp_c': value(raw, 'soc_temp_c'),
    'sd_mounted': value(sd, 'mounted'),
    'sd_device': value(sd, 'device'),
    'sd_free_gb': value(sd, 'free_gb'),
    'sd_total_gb': value(sd, 'total_gb'),
    'sd_free_pct': value(sd, 'free_pct'),
    'camera_connected': value(camera, 'connected'),
    'camera_serial': value(camera, 'serial'),
    'camera_usb_serial': value(camera, 'usb_serial'),
    'camera_product': value(camera, 'product'),
    'camera_calibrated_at': value(camera, 'acquired_at'),
    'camera_baseline_m': value(camera, 'baseline_m'),
    'gloves_connected': value(gloves, 'connected'),
    'left_connected': value(left, 'connected'),
    'left_serial': value(left, 'serial'),
    'left_firmware': value(left, 'firmware'),
    'left_tty': value(left, 'tty'),
    'right_connected': value(right, 'connected'),
    'right_serial': value(right, 'serial'),
    'right_firmware': value(right, 'firmware'),
    'right_tty': value(right, 'tty'),
    'recordings_count': value(recordings, 'count'),
    'recordings_latest': value(recordings, 'latest'),
    'bt_name': value(bluetooth, 'name'),
  };
}

/// One RFC 4180-compatible CSV record, without its line terminator.
/// Null becomes empty, quotes double, and comma/quote/CR/LF trigger quoting.
String csvLine(List<Object?> values) => values
    .map((value) {
      final field = value?.toString() ?? '';
      return field.contains(RegExp('[,"\\r\\n]'))
          ? '"${field.replaceAll('"', '""')}"'
          : field;
    })
    .join(',');

/// Deterministic demo/fixture JSON in the real board collector's schema.
/// Scenarios: normal, missing (all peripherals absent), recording, unassigned
/// (one glove is visible but its firmware has not identified a hand yet).
Map<String, dynamic> sampleStatus(int seq, {String scenario = 'normal'}) {
  if (!const [
    'normal',
    'missing',
    'recording',
    'unassigned',
  ].contains(scenario)) {
    throw ArgumentError.value(scenario, 'scenario', 'Unknown sample scenario');
  }
  final missing = scenario == 'missing';
  final unassigned = scenario == 'unassigned';
  final timestamp = DateTime.utc(
    2026,
    10,
    12,
    9,
  ).add(Duration(seconds: seq)).toIso8601String();
  return <String, dynamic>{
    'device': boardName,
    'roles_version': 1,
    'seq': seq,
    'ts': '${timestamp.substring(0, timestamp.indexOf('.'))}Z',
    'uptime_s': 3600.0 + seq,
    'state': scenario == 'recording' ? 'RECORDING' : 'IDLE',
    'soc_temp_c': 48.25,
    'sd': missing
        ? <String, dynamic>{'mounted': false, 'mount': '/mnt/sdcard'}
        : <String, dynamic>{
            'mounted': true,
            'mount': '/mnt/sdcard',
            'device': '/dev/mmcblk1p1',
            'fstype': 'exfat',
            'free_gb': 93.6,
            'total_gb': 127.86,
            'free_pct': 73.2,
          },
    'camera': missing
        ? <String, dynamic>{'connected': false}
        : <String, dynamic>{
            'connected': true,
            'serial': 'ZXCZ-3346-202609220001',
            'usb_serial': '0152312181647',
            'product': 'YCTC Stereo Camera',
            'acquired_at': '2026-10-12T08:59:50Z',
            'baseline_m': 0.06,
          },
    'devices': <String, dynamic>{
      'ego': cameraStatus(missing, serial: 'ZXCZ-3346-202609220001'),
      'gripper1': missing || unassigned
          ? <String, dynamic>{'connected': false, 'role': 'gripper1'}
          : <String, dynamic>{
              'connected': true,
              'role': 'gripper1',
              'serial': 'ZXCZ-1009-3290-0001',
              'tty': '/dev/ttyACM0',
            },
      'gripper2': missing || unassigned
          ? <String, dynamic>{'connected': false, 'role': 'gripper2'}
          : <String, dynamic>{
              'connected': true,
              'role': 'gripper2',
              'serial': 'ZXCZ-0928-3290-0002',
              'tty': '/dev/ttyACM1',
            },
    },
    // 兼容旧版测试载荷；新 App 不再把这些设备称为 gloves。
    'gloves': <String, dynamic>{
      'connected': missing ? 0 : (unassigned ? 1 : 2),
      'left': missing || unassigned
          ? <String, dynamic>{'connected': false}
          : <String, dynamic>{
              'connected': true,
              'serial': 'STOUCH-L-001',
              'firmware': '1.0.11',
              'tty': '/dev/ttyACM0',
              'side': 'left',
            },
      'right': missing || unassigned
          ? <String, dynamic>{'connected': false}
          : <String, dynamic>{
              'connected': true,
              'serial': 'STOUCH-R-002',
              'firmware': '1.0.12',
              'tty': '/dev/ttyACM1',
              'side': 'right',
            },
      if (unassigned)
        'unassigned': <Map<String, dynamic>>[
          <String, dynamic>{
            'connected': true,
            'serial': 'STOUCH-U-003',
            'firmware': '',
            'tty': '/dev/ttyACM0',
            'side': 'unknown',
          },
        ],
    },
    'recordings': <String, dynamic>{
      'count': missing ? 0 : (scenario == 'recording' ? 13 : 12),
      'latest': missing
          ? null
          : (scenario == 'recording' ? '000013' : '000012'),
    },
    'bluetooth': <String, dynamic>{'name': boardName, 'adapter': 'hci0'},
  };
}

Map<String, dynamic> cameraStatus(bool missing, {required String serial}) =>
    missing
    ? <String, dynamic>{'connected': false, 'role': 'ego'}
    : <String, dynamic>{
        'connected': true,
        'role': 'ego',
        'serial': serial,
        'product': 'YCTC Stereo Camera',
      };
