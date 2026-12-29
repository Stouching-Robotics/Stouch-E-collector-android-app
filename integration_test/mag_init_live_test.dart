import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/log_store.dart';

// Operator-authorized real board test through original-fragment netsim relay.
// No synthetic fallback, auto retries, global Bluetooth resets, or bond deletion.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'actual magnetic readiness reaches native Android emulator and gates recording',
    (tester) async {
      final c = MonitorController(
        transport: AndroidBleTransport(),
        logStore: SessionLog(),
        scanDuration: const Duration(seconds: 20),
      );
      final http = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      final observed = <Map<String, dynamic>>[];
      final phases = <Map<String, dynamic>>[];
      Object? failure;
      String? ownedStartId, ownedStopId;
      Map<String, dynamic>? start, stop;
      bool success = false;
      void observe() {
        if (c.status != null &&
            (observed.isEmpty || observed.last['seq'] != c.status!.seq)) {
          observed.add(Map.of(c.status!.raw));
        }
      }

      c.addListener(observe);
      Future<Map<String, dynamic>> endpoint(
        String path, [
        Map<String, dynamic>? body,
      ]) async {
        final uri = Uri.parse('http://10.0.2.2:8766/$path');
        final req = body == null
            ? await http.getUrl(uri)
            : await http.postUrl(uri);
        if (body != null) {
          final bytes = utf8.encode(jsonEncode(body));
          req.headers.contentType = ContentType.json;
          req.contentLength = bytes.length;
          req.add(bytes);
        }
        final response = await req.close();
        final text = await utf8.decoder.bind(response).join();
        expect(response.statusCode, 200);
        return jsonDecode(text) as Map<String, dynamic>;
      }

      Future<void> waitFor(
        bool Function() condition,
        String label,
        int seconds,
      ) async {
        final timer = Stopwatch()..start();
        while (!condition() && timer.elapsed < Duration(seconds: seconds)) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          await tester.pump();
        }
        expect(
          condition(),
          true,
          reason: '$label: ${c.message} / ${c.commandResult?.message}',
        );
      }

      Future<void> press(String key) async {
        final f = find.byKey(ValueKey(key)).first;
        await tester.ensureVisible(f);
        await tester.pump();
        await tester.tap(f);
        await tester.pump();
      }

      Map<String, dynamic> snapshot() => {
        'state': c.status?.state,
        'connected': c.connected,
        'gate': c.controlReport['glove_init'],
        'can_start': c.canStartRecording,
        'can_stop': c.canStopRecording,
        'pending': c.pendingCommand?.id,
      };
      try {
        await tester.pumpWidget(MonitorApp(controller: c));
        await tester.pump();
        final health = await endpoint('health');
        expect(health['physical_connected'], true);
        expect(health['direct_android_rf'], false);
        await c.scan();
        await waitFor(
          () => c.devices.any((d) => d.target),
          'real board relay advertisement',
          25,
        );
        await c.connect(c.devices.firstWhere((d) => d.target));
        await waitFor(
          () => c.connected && c.status != null,
          'real EVENT payload',
          20,
        );
        expect(c.simulated, false);
        expect(c.status!.raw.containsKey('_test_sender'), false);
        await waitFor(() => c.gloveInit.valid, 'native readiness schema', 15);
        phases.add({'phase': 'initial', 'snapshot': snapshot()});
        expect(
          c.status!.state,
          'IDLE',
          reason: 'Never affect an unrelated recording',
        );
        if (!c.gloveInit.canRecordAt(c.statusElapsed)) {
          expect(c.canStartRecording, false);
          await c
              .startRecording(); // Controller preflight must not write CONTROL.
          expect(c.pendingCommand, isNull);
          phases.add({'phase': 'blocked_controller', 'snapshot': snapshot()});
          await waitFor(
            () => c.canStartRecording,
            'operator initialized all attached gloves',
            100,
          );
        }
        await waitFor(() => c.canStartRecording, 'fresh IDLE and SDK gate', 15);
        await press('record_start_button');
        ownedStartId = c.pendingCommand?.id;
        await waitFor(
          () =>
              c.commandResult?.action == 'start' &&
              c.commandResult?.ok == true &&
              c.status?.state == 'RECORDING',
          'matching start acknowledgment',
          30,
        );
        start = Map.of(c.commandResult!.report);
        ownedStartId = c.commandResult!.id;
        phases.add({'phase': 'recording', 'snapshot': snapshot()});
        final duration = Stopwatch()..start();
        while (duration.elapsed < const Duration(seconds: 8)) {
          await Future<void>.delayed(const Duration(seconds: 1));
          await tester.pump();
          expect(c.connected, true);
          expect(c.status!.state, 'RECORDING');
        }
        await waitFor(() => c.canStopRecording, 'safe fresh stop', 15);
        await press('record_stop_button');
        ownedStopId = c.pendingCommand?.id;
        await waitFor(
          () =>
              c.commandResult?.action == 'stop' &&
              c.commandResult?.ok == true &&
              c.status?.state == 'IDLE',
          'matching final stop acknowledgment',
          30,
        );
        stop = Map.of(c.commandResult!.report);
        ownedStopId = c.commandResult!.id;
        phases.add({'phase': 'stopped', 'snapshot': snapshot()});
        success = true;
      } catch (e) {
        failure = e;
        rethrow;
      } finally {
        // Unknown command outcomes must never cause a cleanup replay; board checked by operator.
        final report = {
          'success': success,
          'error': failure?.toString(),
          'direct_android_rf': false,
          'real_upstream_ble': true,
          'observed': observed,
          'phases': phases,
          'start_id': ownedStartId,
          'stop_id': ownedStopId,
          'start': start,
          'stop': stop,
        };
        try {
          await endpoint('report', report);
        } catch (_) {}
        c.removeListener(observe);
        await tester.pumpWidget(const SizedBox.shrink());
        await c.shutdown();
        c.dispose();
        http.close(force: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
