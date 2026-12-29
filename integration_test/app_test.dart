import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rv1126_monitor/app_preferences.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/log_store.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android end-to-end: simulate, stream, hotplug, reconnect, disk export',
    (tester) async {
      final log = SessionLog();
      final controller = MonitorController(
        transport: AndroidBleTransport(),
        logStore: log,
      );
      Future<void> press(String key) async {
        final finder = find.byKey(ValueKey(key));
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      final prefs = AppPreferences(persist: false);
      try {
        // Simulation is internal test injection only. There is no production UI
        // switch, scan or connection entry for simulated hardware.
        await controller.setSimulated(true);
        await controller.scan();
        await controller.connect(controller.devices.first);
        await prefs.setDetailedInformation(true);
        await tester.pumpWidget(
          MonitorApp(controller: controller, prefs: prefs),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('mode_switch')), findsNothing);
        expect(controller.simulated, true);
        expect(find.byKey(const ValueKey('fixture_warning')), findsOneWidget);
        expect(controller.connected, true);
        await controller.setLogging(true);
        await tester.pump(const Duration(seconds: 5));
        expect(controller.records, greaterThanOrEqualTo(5));
        expect(controller.missing, 0);
        expect(controller.badFrames, 0);
        await press('nav_status');
        expect(find.text('ZXCZ-3346-202609220001'), findsWidgets);
        controller.setScenario('missing');
        await tester.pumpAndSettle();
        expect(controller.status!.sdMounted, false);
        expect(controller.status!.cameraConnected, false);
        controller.setScenario('unassigned');
        await tester.pumpAndSettle();
        expect(controller.status!.gloves['unassigned'], isNotEmpty);
        controller.setScenario('recording');
        await tester.pumpAndSettle();
        expect(controller.status!.state, 'RECORDING');
        controller.simulateDrop();
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(controller.connected, true);
        expect(controller.reconnects, 1);
        // Exact-rate 30s stream on Android; logs use actual native app documents directory.
        final before = controller.records;
        await tester.pump(const Duration(seconds: 30));
        expect(controller.records - before, greaterThanOrEqualTo(29));
        await controller.setLogging(false);
        final exported = await log.snapshot();
        final csv = await exported[0].readAsLines();
        final jsonl = await exported[1].readAsLines();
        expect(csv.length, jsonl.length + 1);
        expect(jsonl.length, greaterThanOrEqualTo(35));
        expect(jsonDecode(jsonl.last)['_source'], 'simulation');
        expect(csv.first.split(',').length, 29);
        final report = {
          'test': 'Android offline end-to-end',
          'records': controller.records,
          'missing': controller.missing,
          'frames': controller.frames,
          'bad': controller.badFrames,
          'reconnects': controller.reconnects,
          'csv_rows': csv.length - 1,
          'jsonl_rows': jsonl.length,
          'log_path': log.path,
        };
        await File(
          '${log.path}/integration_report.json',
        ).writeAsString(jsonEncode(report), flush: true);
        debugPrint('RV1126_INTEGRATION_RESULT ${jsonEncode(report)}');
        await controller.disconnect();
        expect(controller.connected, false);
        await controller.setSimulated(false);
        expect(controller.status, null);
        expect(controller.simulated, false);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.shutdown();
        controller.dispose();
        prefs.dispose();
      }
    },
  );
}
