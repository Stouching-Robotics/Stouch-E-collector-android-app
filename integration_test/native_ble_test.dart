import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/log_store.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android native BLE scans/connects/subscribes to independent Bumble peripheral',
    (tester) async {
      final store = SessionLog();
      final controller = MonitorController(
        transport: AndroidBleTransport(),
        logStore: store,
        scanDuration: const Duration(seconds: 20),
      );
      try {
        await tester.pumpWidget(MonitorApp(controller: controller));
        await tester.pumpAndSettle();
        expect(controller.simulated, false);
        await controller.scan();
        for (
          var i = 0;
          i < 15 && !controller.devices.any((d) => d.target);
          i++
        ) {
          await tester.pump(const Duration(seconds: 1));
        }
        final target = controller.devices.where((d) => d.target).firstOrNull;
        expect(
          target,
          isNotNull,
          reason:
              'Independent BLE fixture must advertise; ${controller.message}',
        );
        await controller.setLogging(true);
        await controller.connect(target!);
        expect(controller.connected, true, reason: controller.message);
        expect(controller.status!.raw['device'], 'rv1126_test');
        expect(controller.status!.camera['serial'], startsWith('ZXCZ-'));
        final before = controller.records;
        await tester.pump(const Duration(seconds: 15));
        expect(controller.records - before, greaterThanOrEqualTo(10));
        expect(controller.missing, 0);
        expect(controller.badFrames, 0);
        final http = HttpClient();
        Future<void> fixture(String action) async {
          final request = await http.getUrl(
            Uri.parse('http://10.0.2.2:8766/$action'),
          );
          final response = await request.close();
          expect(response.statusCode, 200);
          await response.drain<void>();
        }

        try {
          await fixture('scenario/missing');
          await tester.pump(const Duration(seconds: 2));
          expect(controller.status!.sdMounted, false);
          expect(controller.status!.cameraConnected, false);
          await fixture('scenario/unassigned');
          await tester.pump(const Duration(seconds: 2));
          expect(controller.status!.gloves['unassigned'], isNotEmpty);
          await fixture('scenario/recording');
          await tester.pump(const Duration(seconds: 2));
          expect(controller.status!.state, 'RECORDING');
          await fixture('drop');
          for (
            var i = 0;
            i < 12 && (controller.reconnects == 0 || !controller.connected);
            i++
          ) {
            await tester.pump(const Duration(seconds: 1));
          }
          expect(controller.reconnects, greaterThanOrEqualTo(1));
          expect(controller.connected, true, reason: controller.message);
          await fixture('scenario/normal');
        } finally {
          http.close(force: true);
        }
        // Exercise real cancellation/unsubscribe and a new native GATT session.
        await controller.disconnect();
        expect(controller.connected, false);
        await controller.connect(target);
        expect(controller.connected, true);
        await tester.pump(const Duration(seconds: 3));
        await controller.setLogging(false);
        final files = await store.snapshot();
        final csv = await files[0].readAsLines(),
            jsonl = await files[1].readAsLines();
        expect(csv.length, jsonl.length + 1);
        expect(jsonl.length, greaterThanOrEqualTo(15));
        expect(jsonDecode(jsonl.last)['_source'], 'ble');
        final report = {
          'test': 'Android native BLE + independent Bumble/netsim fixture',
          'physical_board': false,
          'simulated_in_app': controller.simulated,
          'target': target.id,
          'records': controller.records,
          'frames': controller.frames,
          'bad': controller.badFrames,
          'missing': controller.missing,
          'reconnects': controller.reconnects,
          'csv_rows': csv.length - 1,
          'jsonl_rows': jsonl.length,
          'log_path': store.path,
        };
        await File(
          '${store.path}/native_ble_report.json',
        ).writeAsString(jsonEncode(report), flush: true);
        debugPrint('RV1126_NATIVE_BLE_RESULT ${jsonEncode(report)}');
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.shutdown();
        controller.dispose();
      }
    },
  );
}
