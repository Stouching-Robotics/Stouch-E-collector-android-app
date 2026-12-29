import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/status_presentation.dart';

// 使用PC原生rv-ble经私有D-Bus实际读出的报文，核对C++/Dart两端契约。
// 单独执行时需传 --dart-define=NATIVE_STATUS_FIXTURES=/绝对路径/status-wire-fixtures.json。
void main() {
  const path = String.fromEnvironment('NATIVE_STATUS_FIXTURES');
  test('原生C++兜底与无SD报文可被手机端按相同含义解析', () {
    final fixtures =
        jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    final unavailable = BoardStatus.fromJson(
      fixtures['unavailable'] as Map<String, dynamic>,
    );
    expect(recordingStatusLabel(unavailable), '等待设备运行时就绪');
    for (final role in [
      unavailable.ego,
      unavailable.gripper1,
      unavailable.gripper2,
    ]) {
      expect(role.containsKey('connected'), false);
      expect(deviceRoleStatusLabel(role), '尚未检测');
    }
    final noSd = BoardStatus.fromJson(
      fixtures['no_sd'] as Map<String, dynamic>,
    );
    expect(noSd.sdMounted, false);
    expect(deviceRoleStatusLabel(noSd.gripper1), '已连接，待初始化');
    expect(deviceRoleStatusLabel(noSd.gripper2), '未连接');
    expect(deviceRoleStatusLabel(noSd.ego), '尚未检测');
  }, skip: path.isEmpty ? '需先生成原生BLE状态报文' : false);
}
