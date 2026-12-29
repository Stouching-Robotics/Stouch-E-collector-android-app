import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android can report Bluetooth off without crashing', (
    tester,
  ) async {
    final controller = MonitorController(transport: AndroidBleTransport());
    try {
      await tester.pumpWidget(MonitorApp(controller: controller));
      await controller.scan();
      await tester.pump(const Duration(seconds: 2));
      expect(controller.scanning, false);
      expect(controller.message, contains('蓝牙'));
      expect(controller.connected, false);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.shutdown();
      controller.dispose();
    }
  });
}
