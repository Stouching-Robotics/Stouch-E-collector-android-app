// 文件职责（阅读导航）
// 读取Android配对状态作为写入前提示，配对标记不等于当前链路已安全可控。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'package:flutter/services.dart';

/// Android's bond state is only a preflight hint. BONDED can mean a classic
/// bond; it does not prove that this BLE connection has a usable encrypted key.
enum RecordingBondState { none, bonding, bonded }

/// This exception is raised BEFORE a CONTROL write, never from an ATT failure.
class RecordingPairingRequiredException implements Exception {
  const RecordingPairingRequiredException(this.state);
  final RecordingBondState state;
  @override
  String toString() => state == RecordingBondState.bonding
      ? '系统正在配对；本次录制指令未发送。请完成系统配对和板端授权后重新点击。'
      : '需要先配对/授权录制；本次录制指令未发送。请先让板端授权此手机蓝牙地址，在系统蓝牙设置与 rv1126_test 配对后重新连接。';
}

/// Native preflight failed; the caller has not attempted a CONTROL write.
class RecordingPairingCheckException implements Exception {
  const RecordingPairingCheckException(this.reason);
  final String reason;
  @override
  String toString() => '无法确认系统配对状态；本次录制指令未发送。$reason';
}

const recordingPairRepairAdvice =
    '系统显示已配对也不保证 BLE 密钥有效。若首次控制即断开或认证失败，请在系统蓝牙设置取消该板的配对，由管理员重新授权此手机并清理仅此手机的板端旧绑定，再重新配对/连接；不会自动取消配对或重发录制指令。';

/// Native operations are explicit and separate from command dispatch so a
/// system pairing dialog cannot outlive the recording command's deadline.
class RecordingPairing {
  const RecordingPairing({
    this.channel = const MethodChannel('rv1126/platform'),
  });
  final MethodChannel channel;

  Future<RecordingBondState> bondState(String address) async {
    final int? state;
    try {
      state = await channel.invokeMethod<int>('recordingBondState', {
        'address': address,
      });
    } on PlatformException catch (error) {
      throw RecordingPairingCheckException(error.message ?? error.code);
    } on MissingPluginException {
      throw const RecordingPairingCheckException('请安装包含配对检查的新版本 App');
    }
    return switch (state) {
      10 => RecordingBondState.none,
      11 => RecordingBondState.bonding,
      12 => RecordingBondState.bonded,
      _ => throw const RecordingPairingCheckException('系统返回未知蓝牙配对状态'),
    };
  }

  Future<void> requireBond(String address) async {
    final state = await bondState(address);
    if (state != RecordingBondState.bonded) {
      throw RecordingPairingRequiredException(state);
    }
  }

  /// User-initiated only: no CONTROL write or automatic retry follows pairing.
  Future<RecordingBondState> requestPairing(String address) async {
    final state = await channel.invokeMethod<int>('requestRecordingPairing', {
      'address': address,
    });
    if (state != 12) {
      throw StateError('系统配对未完成；未发送录制指令。$recordingPairRepairAdvice');
    }
    return RecordingBondState.bonded;
  }
}
