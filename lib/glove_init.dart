/// Defensive view of CONTROL's SDK magnetic-initialization gate.
/// Never coerce strings/numbers into booleans or use a fixed sensor denominator.
class GloveInitHand {
  GloveInitHand.fromJson(Object? value) {
    final map = value is Map ? value : const {};
    present = map['present'] is bool ? map['present'] as bool : null;
    state = map['state'] is String ? map['state'] as String : 'unknown';
    kind =
        const [
          'tactile_imu',
          'tactile',
          'fingertip',
          'sync_pulse',
        ].contains(map['kind'])
        ? map['kind'] as String
        : 'unknown';
    syncMode = map['sync_mode'] is String ? map['sync_mode'] as String : null;
    side = map['side'] is String ? map['side'] as String : null;
    ready = map['ready'] is bool ? map['ready'] as bool : null;
    readyCount = _boundedInt(map['ready_count'], maxCount);
    freshCount = _boundedInt(map['fresh_count'], maxCount);
    ageMs = _boundedInt(map['age_ms'], maxAgeMs);
    valid =
        value is Map &&
        present != null &&
        (!map.containsKey('sync_mode') ||
            const ['unknown', 'free_running', 'fsin'].contains(syncMode)) &&
        (!map.containsKey('side') || const ['left', 'right'].contains(side)) &&
        ready != null &&
        map['state'] is String &&
        const [
          'absent',
          'unknown',
          'initializing',
          'ready',
          'stale',
        ].contains(state) &&
        readyCount != null &&
        freshCount != null &&
        readyCount! <= freshCount! &&
        map.containsKey('age_ms') &&
        (map['age_ms'] == null || ageMs != null) &&
        (present == true ? state != 'absent' : state == 'absent') &&
        (present == true ||
            (ready == false &&
                readyCount == 0 &&
                freshCount == 0 &&
                ageMs == null)) &&
        (ready == true
            ? state == 'ready' && _meetsReadinessContract
            : state != 'ready');
  }

  // 0x05 has at most 16 physical channels; the valid-entry denominator varies.
  static const maxCount = 16;
  static const maxAgeMs = 0x7fffffff;
  static const freshnessMs = 5000;
  bool? present, ready;
  String state = 'unknown';

  /// "tactile_imu" (IMU + magnetometer), "tactile" (pure tactile) or "fingertip".
  /// Defaults to unknown so a hand built outside fromJson never throws a
  /// late-initialization error when read.
  String kind = 'unknown';
  String? syncMode, side;
  int? readyCount, freshCount, ageMs;
  bool valid = false;

  /// Human readable device type shown next to the hand state.
  String get kindLabel =>
      const {
        'tactile_imu': '触觉 + IMU',
        'fingertip': '指套',
        'tactile': '纯触觉',
        'sync_pulse': '同步触发采集',
        'unknown': '类型未知',
      }[kind] ??
      '类型未知';

  bool get meetsSdkThreshold =>
      present == true &&
      freshCount != null &&
      freshCount! > 0 &&
      readyCount != null &&
      readyCount! * 4 >= freshCount! * 3 &&
      ageMs != null &&
      ageMs! <= freshnessMs;

  // Only explicit fingertip + transport evidence may use the new contract.
  // Old v1 reports without sync_mode retain their original SDK75 validation.
  bool get hasTypedFingerReadiness =>
      kind == 'fingertip' &&
      const ['fsin', 'free_running'].contains(syncMode) &&
      ageMs != null;
  bool get usesCachedFsinIdentity =>
      hasTypedFingerReadiness && syncMode == 'fsin';
  bool get _meetsReadinessContract =>
      present == true &&
      (hasTypedFingerReadiness
          ? (usesCachedFsinIdentity || ageMs! <= freshnessMs)
          : meetsSdkThreshold);

  bool readyAt(Duration elapsed) =>
      valid &&
      ready == true &&
      _meetsReadinessContract &&
      elapsed >= Duration.zero &&
      (usesCachedFsinIdentity ||
          ageMs! + elapsed.inMilliseconds <= freshnessMs);

  String get label {
    if (!valid) return '状态无效';
    return const {
      'absent': '未接入',
      'unknown': '初始化状态未知',
      'initializing': '初始化中',
      'ready': '初始化就绪',
      'stale': '状态陈旧',
    }[state]!;
  }
}

int? _boundedInt(Object? value, int max) =>
    value is int && value >= 0 && value <= max ? value : null;

class GloveInitGate {
  GloveInitGate.fromJson(Object? value) {
    final map = value is Map ? value : const {};
    missing = value == null;
    left = GloveInitHand.fromJson(map['left']);
    right = GloveInitHand.fromJson(map['right']);
    reason = map['reason'] is String ? map['reason'] as String : 'unknown';
    reportedCanRecord = map['can_record'] == true;
    acceptsSingleHand =
        map['record_available'] == true || map['record_left_only'] == true;
    hint = map['hint'] is String ? map['hint'] as String : null;
    profile = map['device_profile'] is String
        ? map['device_profile'] as String
        : null;
    valid =
        value is Map &&
        map['version'] is int &&
        map['version'] == 1 &&
        map['policy'] == 'sdk75' &&
        map['can_record'] is bool &&
        map['reason'] is String &&
        const [
          'ready',
          'no_gloves',
          'initializing',
          'unknown',
          'stale',
          'unresolved',
          'device_mix_unsupported',
        ].contains(reason) &&
        left.valid &&
        right.valid &&
        (left.side == null || left.side == 'left') &&
        (right.side == null || right.side == 'right') &&
        (!map.containsKey('device_profile') ||
            const [
              'stereo_only',
              'stereo_glove',
              'stereo_fingertip',
              'unsupported',
              'unresolved',
            ].contains(profile)) &&
        _profileConsistent;
  }

  late final bool missing, valid, reportedCanRecord, acceptsSingleHand;

  /// Optional board hint, e.g. "check_sync_usb" after re-enumeration and a
  /// camera wake burst both failed to reach a glove.
  String? hint, profile;
  late final String reason;
  late final GloveInitHand left, right;

  bool get unsupportedCombination {
    final kinds = [
      if (left.present == true) left.kind,
      if (right.present == true) right.kind,
    ];
    return profile == 'unsupported' ||
        reason == 'device_mix_unsupported' ||
        (kinds.contains('fingertip') &&
            kinds.any((k) => k == 'tactile' || k == 'tactile_imu'));
  }

  bool get _profileConsistent {
    final hands = [left, right].where((h) => h.present == true).toList();
    switch (profile) {
      case 'stereo_only':
        return hands.isEmpty;
      case 'stereo_fingertip':
        return hands.isNotEmpty && hands.every((h) => h.kind == 'fingertip');
      case 'stereo_glove':
        return hands.isNotEmpty &&
            hands.every((h) => h.kind == 'tactile' || h.kind == 'tactile_imu');
      default:
        return true; // Absent field: backward-compatible v1 report.
    }
  }

  bool canRecordAt(Duration elapsed) {
    if (!valid ||
        unsupportedCombination ||
        !reportedCanRecord ||
        elapsed < Duration.zero) {
      return false;
    }
    final hands = [left, right];
    if (reason == 'no_gloves') {
      return hands.every((hand) => hand.present == false);
    }
    return reason == 'ready' &&
        hands.any((hand) => hand.present == true) &&
        hands.every(
          (hand) =>
              acceptsSingleHand && hand.present == false ||
              hand.readyAt(elapsed),
        );
  }

  String explanationAt(Duration elapsed) {
    if (hint == 'check_sync_usb') {
      return '请检查同步线和 USB 连接：板端已重枚举并试过相机唤醒，指套仍无响应';
    }
    if (missing) return '板端未提供磁力计初始化状态';
    if (!valid) return '设备初始化状态无效或协议版本不支持，禁止开始录制';
    if (unsupportedCombination) return '不支持手套与指套混接，请接入同一类型设备';
    if (canRecordAt(elapsed)) {
      return reason == 'no_gloves' ? '未接入手套：允许仅相机录制' : '所有已接入设备初始化就绪';
    }
    if (reason == 'ready' && reportedCanRecord) {
      return '设备状态陈旧或未达到就绪阈值，禁止开始录制';
    }
    return {
          'initializing': profile == 'stereo_fingertip'
              ? '指套初始化中，请保持连接后等待就绪'
              : '手套磁力计初始化中，请移动手套后等待就绪',
          'unknown': '设备初始化状态未知，禁止开始录制',
          'stale': '设备状态陈旧（需 ≤5 秒内的新数据），禁止开始录制',
          'unresolved': '存在未分配或未识别设备，禁止开始录制',
        }[reason] ??
        '设备尚未就绪，禁止开始录制';
  }
}

/// Demo gate uses the same schema as native CONTROL, never a UI-only bypass.
Map<String, dynamic> sampleGloveInit({String scenario = 'normal'}) {
  final absent = scenario == 'missing' || scenario == 'unassigned';
  Map<String, dynamic> hand() => {
    'present': !absent,
    'state': absent ? 'absent' : 'ready',
    'ready': !absent,
    'ready_count': absent ? 0 : 12,
    'fresh_count': absent ? 0 : 16,
    'age_ms': absent ? null : 0,
  };
  return {
    'version': 1,
    'policy': 'sdk75',
    'can_record': scenario != 'unassigned',
    'reason': scenario == 'unassigned'
        ? 'unresolved'
        : (absent ? 'no_gloves' : 'ready'),
    'left': hand(),
    'right': hand(),
  };
}
