// 文件职责（阅读导航）
// 把录制/设备状态转成中文标签，避免把BLE连接当作设备就绪。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

/// 板端事实与中文显示分开处理：蓝牙已连接不代表设备已检测或初始化完成。
/// 此文件不创建设备状态，也不根据SD卡状态推断相机/夹爪是否连接。
library;

import 'protocol.dart';

/// 覆盖常驻运行时和旧录制器的状态；服务未上报时给出明确原因。
String recordingStatusLabel(BoardStatus? status) {
  if (status == null) return '尚未收到录制状态';
  if (status.deviceStatusUnavailable) return '等待设备运行时就绪';
  if (status.cleaningFailedStart) return '开录未成功，正在清理';
  return const {
        'WAIT_DEVICES': '等待设备',
        'CLEANING': '清理设备连接中',
        'INITIALIZING': '设备初始化中',
        'READY': '就绪',
        'BASELINE': '采集触觉基线中',
        'FAULT': '设备运行故障',
        'ARMING': '准备录制中',
        'IDLE': '待机',
        'RECORDING': '正在录制',
        'COMPLETE': '录制完成',
        'ERROR': '录制失败',
        'SD_ERROR': '存储故障',
        'DEVICE_ERROR': '设备故障',
        'BOOT_CALIB': '标定中',
        'FLUSHING': '保存中',
        'STOPPED': '已停止',
      }[status.state.toUpperCase()] ??
      '未识别的录制状态';
}

/// connected只接受真实布尔值；缺失/错误类型不等于false。
String deviceRoleStatusLabel(
  Map<String, dynamic>? role, {
  bool sourceUnavailable = false,
}) {
  if (sourceUnavailable || role == null) return '尚未检测';
  if (role['enabled'] == false) return '未启用';
  final state = role['state'];
  final reason = role['reason'] is String
      ? (role['reason'] as String).trim()
      : '';
  if (role['connected'] == false || state == 'missing') return '未连接';
  if (state == 'incomplete') return reason.isNotEmpty ? reason : '必需组件未连接';
  if (state == 'not_checked') return '尚未检测';
  if (state == 'waiting_initialization') {
    return reason.isNotEmpty ? reason : '待初始化';
  }
  if (state == 'initializing' || state == 'INITIALIZING') {
    return reason.isNotEmpty ? reason : '初始化中';
  }
  if (state == 'fault' || state == 'FAULT') {
    return reason.isNotEmpty ? reason : '设备故障';
  }
  if (role['connected'] == true) {
    return role['ready'] == false ? '已连接，未就绪' : '已连接';
  }
  return '尚未检测';
}

/// 比“此设备不支持”更准确：当前缺的是运行时状态，不是蓝牙硬件能力。
String? runtimeStatusHint(BoardStatus? status) {
  if (status == null) return null;
  if (status.deviceStatusUnavailable) {
    return '设备状态服务未就绪或状态已过期，尚未检测设备；录制不可用';
  }
  return const {
    'WAIT_DEVICES': '等待必需设备连接并完成初始化',
    'CLEANING': '正在清理旧设备连接，暂不能录制',
    'INITIALIZING': '正在初始化设备，暂不能录制',
    'BASELINE': '正在采集触觉基线，请等待完成',
    'FAULT': '设备运行异常，请检查板端日志',
  }[status.state.toUpperCase()];
}

/// 普通界面展示可读的板端原因；原始错误码保留在详细信息和日志中。
String recordingErrorLabel(String error) =>
    RegExp(r'[\u4e00-\u9fff]').hasMatch(error) ? error : '采集异常，请查看日志或详细信息';
