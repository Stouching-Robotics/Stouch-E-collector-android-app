// 文件职责（阅读导航）
// 手机程序入口，创建共享 BLE 实例与 MultiBoardManager（支持多连直切）并启动界面。
// 链路：界面 → MultiBoardManager → MonitorController → BLE传输/协议 → 板端控制器。

import 'package:flutter/material.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'ble_transport.dart';
import 'dashboard.dart';
import 'multi_board_manager.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final version = await AndroidBleTransport.platform.invokeMethod<String>(
    'appVersion',
  );
  final sharedBle = FlutterReactiveBle();
  final manager = MultiBoardManager(
    transportFactory: () => AndroidBleTransport(ble: sharedBle),
  );
  runApp(
    MonitorApp(manager: manager, appVersion: version == null ? '—' : 'v$version'),
  );
}
