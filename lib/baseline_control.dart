// 文件职责（阅读导航）
// 解析兼容的手套ADC基线控制结果与忙碌状态。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

/// ADC baseline metadata only. ADC matrices remain on the board, never on BLE.
class AdcBaselineHand {
  AdcBaselineHand.fromJson(Object? value) {
    final map = value is Map ? value : const {};
    present = map['present'] is bool ? map['present'] as bool : null;
    serial = map['serial'] is String ? map['serial'] as String : '';
    frames = map['frames'] is int && map['frames'] >= 0 && map['frames'] <= 10
        ? map['frames'] as int
        : null;
    saved = map['saved'] is bool ? map['saved'] as bool : null;
    valid =
        value is Map &&
        map.values.every((item) => item is! List && item is! Map) &&
        present != null &&
        map['serial'] is String &&
        frames != null &&
        saved != null &&
        (present == true
            ? serial.length <= 63 &&
                  RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(serial)
            : serial.isEmpty && frames == 0 && saved == false);
  }

  late final bool valid;
  late final bool? present, saved;
  late final String serial;
  late final int? frames;

  String get label => !valid
      ? '状态不可用'
      : present != true
      ? '未接入'
      : saved == true
      ? '已保存'
      : '未采集';
}

/// Fail closed on absent/old/malformed capability; do not infer support from
/// recording support, connection, saved state or magnetic readiness.
class AdcBaselineControl {
  AdcBaselineControl.fromJson(Object? value) {
    final map = value is Map ? value : const {};
    missing = value == null;
    left = AdcBaselineHand.fromJson(map['left']);
    right = AdcBaselineHand.fromJson(map['right']);
    reportedBusy = map['busy'] == true;
    valid =
        value is Map &&
        map.entries.every(
          (entry) =>
              entry.key == 'left' ||
              entry.key == 'right' ||
              (entry.value is! List && entry.value is! Map),
        ) &&
        map['version'] is int &&
        map['version'] == 1 &&
        map['supported'] is bool &&
        map['busy'] is bool &&
        map['target_frames'] is int &&
        map['target_frames'] == 10 &&
        left.valid &&
        right.valid;
    supported = valid && map['supported'] == true;
  }

  late final bool missing, valid, supported, reportedBusy;
  late final AdcBaselineHand left, right;
  bool get hasGloves =>
      supported && (left.present == true || right.present == true);
  // A board-declared busy bit always blocks recording, even if another field
  // in the baseline report is malformed. Never bypass native capture locking.
  bool get inhibitsRecording => reportedBusy;
  bool get anySaved => supported && (left.saved == true || right.saved == true);
}

String baselineResultExplanation(String code) =>
    const {
      'baseline_saved': '基线已写入板端，按手套序列号保存',
      'baseline_no_gloves': '未接入可识别手套，请检查连接和序列号',
      'baseline_timeout': '未能在时限内取得每只手套的 10 帧新 ADC 数据',
      'baseline_identity_changed': '采集中手套连接或序列号变化，请检查手套后重新采集',
      'baseline_storage_error': '基线保存失败，请检查板端存储',
      'busy': '板端忙碌，请停止录制并等待空闲后重新点击',
    }[code] ??
    '基线采集未完成，请查看详细信息';
