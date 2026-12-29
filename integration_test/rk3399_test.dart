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
    'RK3399 physical BLE sender via exact-frame Windows bridge to Android app',
    (tester) async {
      final store = SessionLog();
      final controller = MonitorController(
        transport: AndroidBleTransport(),
        logStore: store,
        scanDuration: const Duration(seconds: 20),
      );
      final http = HttpClient();
      Future<Map<String, dynamic>> control(String action) async {
        final request = await http.getUrl(
          Uri.parse('http://10.0.2.2:8766/$action'),
        );
        final response = await request.close();
        final value =
            jsonDecode(await utf8.decoder.bind(response).join())
                as Map<String, dynamic>;
        expect(response.statusCode, 200, reason: value.toString());
        return value;
      }

      Future<void> waitFor(
        bool Function() check,
        String description, {
        int seconds = 12,
      }) async {
        for (var i = 0; i < seconds && !check(); i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(check(), true, reason: '$description: ${controller.message}');
      }

      try {
        await tester.pumpWidget(MonitorApp(controller: controller));
        await tester.pumpAndSettle();
        await control('scenario/normal');
        await waitFor(() => true, 'ready');
        await controller.scan();
        await waitFor(() => controller.devices.any((d) => d.target), 'scan');
        final device = controller.devices.firstWhere((d) => d.target);
        await controller.setLogging(true);
        await controller.connect(device);
        expect(controller.connected, true, reason: controller.message);
        expect(controller.simulated, false);
        expect(controller.status!.raw['_test_sender']['board'], 'RK3399');
        expect(
          controller.status!.raw['_test_sender']['hardware_transport'],
          true,
        );
        expect(controller.status!.raw['_test_sender']['payload'], 'fixture');
        final before = controller.records;
        await tester.pump(const Duration(seconds: 20));
        expect(controller.records - before, greaterThanOrEqualTo(15));
        await control('scenario/missing');
        await waitFor(() => controller.status?.sdMounted == false, 'missing');
        expect(controller.status!.cameraConnected, false);
        expect(controller.status!.leftConnected, false);
        expect(controller.status!.sd['free_gb'], isNull);
        await control('scenario/unassigned');
        await waitFor(
          () =>
              controller.status!.gloves['unassigned'] is List &&
              (controller.status!.gloves['unassigned'] as List).isNotEmpty,
          'unassigned',
        );
        await control('scenario/recording');
        await waitFor(
          () => controller.status!.state == 'RECORDING',
          'recording',
        );
        final retryBefore = controller.reconnects;
        await control('drop');
        await waitFor(
          () => controller.reconnects > retryBefore && controller.connected,
          'upstream real BLE drop/recovery',
          seconds: 30,
        );
        await control('scenario/normal');
        await waitFor(
          () =>
              controller.status!.state == 'IDLE' &&
              controller.status!.sdMounted,
          'normal',
        );
        await controller.disconnect();
        expect(controller.connected, false);
        final retries = controller.reconnects;
        await tester.pump(const Duration(seconds: 3));
        expect(controller.reconnects, retries);
        await controller.connect(device);
        expect(controller.connected, true);
        await tester.pump(const Duration(seconds: 5));
        await controller.setLogging(false);
        final files = await store.snapshot();
        final csv = await files[0].readAsLines(),
            jsonl = await files[1].readAsLines();
        final docs = jsonl
            .map((line) => jsonDecode(line) as Map<String, dynamic>)
            .toList();
        expect(csv.length, jsonl.length + 1);
        expect(docs.length, greaterThanOrEqualTo(25));
        expect(
          docs.every(
            (r) =>
                r['_test_sender']['board'] == 'RK3399' && r['_source'] == 'ble',
          ),
          true,
        );
        expect(controller.badFrames, 0);
        expect(controller.droppedMessages, 0);
        final health = await control('health');
        expect(health['queue_drops'], 0);
        expect(health['direct_android_rf'], false);
        final report = {
          'test':
              'RK3399 physical BLE + Windows exact-frame relay + Android native app',
          'direct_android_rf': false,
          'in_app_simulation': controller.simulated,
          'records': controller.records,
          'frames': controller.frames,
          'bad': controller.badFrames,
          'dropped': controller.droppedMessages,
          'missing': controller.missing,
          'reconnects': controller.reconnects,
          'csv_rows': csv.length - 1,
          'jsonl_rows': jsonl.length,
          'bridge': health,
          'csv': await files[0].readAsString(),
          'records_raw': docs,
        };
        final request = await http.postUrl(
          Uri.parse('http://10.0.2.2:8766/report'),
        );
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(report));
        final response = await request.close();
        expect(response.statusCode, 200);
        await response.drain<void>();
        debugPrint(
          'RK3399_APP_RESULT ${jsonEncode({...report}
            ..remove('csv')
            ..remove('records_raw')
            ..remove('bridge'))}',
        );
        expect(tester.takeException(), isNull);
      } finally {
        http.close(force: true);
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.shutdown();
        controller.dispose();
      }
    },
  );
}
