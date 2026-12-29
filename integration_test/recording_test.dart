import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/log_store.dart';

// Run only when the operator explicitly authorizes a real recording test.
// Native Android -> virtual GATT relay -> encrypted Windows BLE -> RV1126B.
// No simulated data, scenarios, collector restart, or command replay.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('authorized physical RV1126B recording start / stop via native Android UI', (
    tester,
  ) async {
    const physicalAddress = '60:48:9C:42:32:C5';
    final store = SessionLog();
    final c = MonitorController(
      transport: AndroidBleTransport(),
      logStore: store,
      scanDuration: const Duration(seconds: 20),
    );
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    final observed = <Map<String, dynamic>>[];
    final phases = <Map<String, dynamic>>[];
    final startAttempts = <Map<String, dynamic>>[];
    Object? failure;
    var recordingConfirmed = false;
    void observe() {
      final raw = c.status?.raw;
      if (raw != null &&
          (observed.isEmpty || observed.last['seq'] != raw['seq'])) {
        observed.add(Map.of(raw));
      }
    }

    c.addListener(observe);
    Map<String, dynamic> metrics() => {
      'at': DateTime.now().toUtc().toIso8601String(),
      'connected': c.connected,
      'records': c.records,
      'state': c.status?.state,
      'pending_id': c.pendingCommand?.id,
      'control': c.controlReport,
      'command_result': c.commandResult == null
          ? null
          : {
              'id': c.commandResult!.id,
              'action': c.commandResult!.action,
              'ok': c.commandResult!.ok,
              'code': c.commandResult!.code,
              'message': c.commandResult!.message,
              'report': c.commandResult!.report,
            },
    };
    Future<Map<String, dynamic>> endpoint(
      String action, {
      Map<String, dynamic>? report,
    }) async {
      return (() async {
        final uri = Uri.parse('http://10.0.2.2:8766/$action');
        final request = report == null
            ? await http.getUrl(uri)
            : await http.postUrl(uri);
        if (report != null) {
          final body = utf8.encode(jsonEncode(report));
          request.headers.contentType = ContentType.json;
          request.contentLength =
              body.length; // Bridge rejects chunked uploads.
          request.add(body);
        }
        final response = await request.close();
        final body = await utf8.decoder.bind(response).join();
        expect(response.statusCode, 200, reason: '$action: $body');
        return body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(body) as Map<String, dynamic>;
      })().timeout(const Duration(seconds: 15));
    }

    Future<void> tick() async {
      await Future<void>.delayed(const Duration(seconds: 1));
      await tester.pump();
    }

    Future<void> waitFor(
      bool Function() ready,
      String description,
      int seconds,
    ) async {
      final clock = Stopwatch()..start();
      while (!ready() && clock.elapsed < Duration(seconds: seconds)) {
        await tick();
      }
      expect(
        ready(),
        true,
        reason: '$description: ${c.commandResult?.message ?? c.message}',
      );
    }

    Future<void> press(String key) async {
      final finder = find.byKey(ValueKey(key)).first;
      await tester.ensureVisible(finder);
      await tester.pump();
      await tester.tap(finder);
      await tester.pump();
    }

    Future<void> waitForStableIdle() async {
      final clock = Stopwatch()..start();
      Duration? idleSince;
      while (clock.elapsed < const Duration(seconds: 35)) {
        // Each explicit retry needs a fresh, uninterrupted five-second IDLE
        // interval. BOOT_CALIB/FLUSHING or stale/disconnected status resets it.
        if (c.canStartRecording) {
          idleSince ??= clock.elapsed;
          if (clock.elapsed - idleSince >= const Duration(seconds: 5)) return;
        } else {
          idleSince = null;
        }
        expect(
          c.status?.state,
          isNot('RECORDING'),
          reason: 'Never retry a start if an unrelated recording is active',
        );
        await tick();
      }
      fail('Fresh IDLE did not remain stable for five seconds; no retry sent');
    }

    Map<String, dynamic>? startResult, stopResult, baseline, startRaw, stopRaw;
    Map<String, dynamic>? healthBefore, healthAfter;
    String? startId, stopId;
    try {
      await tester.pumpWidget(MonitorApp(controller: c));
      await tester.pump();
      healthBefore = await endpoint('health');
      expect(healthBefore['physical_connected'], true);
      expect(
        healthBefore['physical_address'].toString().toUpperCase(),
        physicalAddress,
      );
      expect(healthBefore['direct_android_rf'], false);
      await c.scan();
      await waitFor(
        () => c.devices.any((d) => d.target),
        'Find RV1126 GATT relay',
        20,
      );
      final target = c.devices.firstWhere((d) => d.target);
      await c.setLogging(true);
      await c.connect(target);
      await waitFor(
        () => c.connected && c.status != null,
        'Receive physical state',
        15,
      );
      expect(c.simulated, false);
      expect(
        c.status!.raw.containsKey('_test_sender'),
        false,
        reason:
            'Synthetic fixtures must never receive a real recording command',
      );
      baseline = Map.of(c.status!.raw);
      expect(
        c.status!.state,
        'IDLE',
        reason:
            'Do not stop an existing user recording or issue commands during BOOT_CALIB/FLUSHING',
      );
      await waitFor(
        () => c.canStartRecording,
        'Fresh actual IDLE and supported CONTROL v1',
        10,
      );
      phases.add({'phase': 'baseline', ...metrics()});
      await press('nav_status');
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('record_start_button')).first,
            )
            .onPressed,
        isNotNull,
      );
      // Operator-authorized test retries are separate UI clicks with new IDs,
      // only for confirmed busy rejections. The App never retries commands.
      // Timeout, write failure or disconnect are uncertain and fail immediately.
      for (var attempt = 1; attempt <= 3; attempt++) {
        if (attempt > 1) await waitForStableIdle();
        await press('record_start_button');
        startId = c.pendingCommand?.id ?? c.commandResult?.id;
        expect(startId, matches(RegExp(r'^[0-9a-f]{16}$')));
        expect(
          startAttempts.any((a) => a['id'] == startId),
          false,
          reason: 'Explicit retry must never replay a prior command ID',
        );
        phases.add({
          'phase': 'start_dispatched',
          'attempt': attempt,
          ...metrics(),
        });
        await waitFor(
          () => !c.commandPending,
          'Collector start confirmation (not ATT write)',
          30,
        );
        expect(c.commandResult!.id, startId);
        expect(c.commandResult!.action, 'start');
        startAttempts.add({
          'attempt': attempt,
          'id': startId,
          'ok': c.commandResult!.ok,
          'code': c.commandResult!.code,
          'result': Map.of(c.commandResult!.report),
          'status': Map.of(c.status!.raw),
        });
        if (c.commandResult!.ok == true) break;
        final confirmedBusy =
            c.commandResult!.ok == false && c.commandResult!.code == 'busy';
        if (!confirmedBusy || attempt == 3) {
          fail(
            'Start not confirmed; no uncertain retry: ${c.commandResult!.message}',
          );
        }
        phases.add({
          'phase': 'confirmed_busy_explicit_retry_authorized',
          ...metrics(),
        });
      }
      expect(c.commandResult!.ok, true, reason: c.commandResult!.message);
      expect(c.status!.state, 'RECORDING');
      recordingConfirmed = true;
      startResult = Map.of(c.commandResult!.report);
      startRaw = Map.of(c.status!.raw);
      final take = startResult['current_take'];
      final path = startResult['path'];
      expect(take, isNotNull);
      expect(path, isA<String>());
      expect((path as String).isNotEmpty, true);
      phases.add({'phase': 'recording_confirmed', ...metrics()});
      final before = c.records;
      for (var i = 0; i < 5; i++) {
        await tick();
        expect(c.connected, true);
        expect(c.status!.state, 'RECORDING');
        expect(c.controlReport['current_take'], take);
        expect(c.controlReport['path'], path);
      }
      expect(
        c.records,
        greaterThan(before),
        reason: 'Actual status stream must continue while recording',
      );
      await waitFor(
        () => c.canStopRecording,
        'Fresh RECORDING permits stop',
        5,
      );
      await press('record_stop_button');
      stopId = c.pendingCommand?.id ?? c.commandResult?.id;
      expect(stopId, isNot(startId));
      phases.add({'phase': 'stop_dispatched', ...metrics()});
      await waitFor(
        () => !c.commandPending,
        'Collector stop confirms flush complete',
        30,
      );
      expect(c.commandResult!.id, stopId);
      expect(c.commandResult!.action, 'stop');
      expect(c.commandResult!.ok, true, reason: c.commandResult!.message);
      stopResult = Map.of(c.commandResult!.report);
      expect(
        stopResult['state'],
        'IDLE',
        reason: 'Stop confirms actual flush-completed snapshot',
      );
      // Camera retry may enter BOOT_CALIB immediately after completed stop;
      // wait for a subsequent actual IDLE instead of assuming ack == now.
      await waitFor(
        () => c.connected && c.statusFresh && c.status!.state == 'IDLE',
        'Actual raw IDLE after stop confirmation / calibration retry',
        15,
      );
      stopRaw = Map.of(c.status!.raw);
      expect(stopResult['current_take'], take);
      expect(stopResult['path'], path);
      phases.add({'phase': 'idle_after_flush', ...metrics()});
      healthAfter = await endpoint('health');
      final writesBefore = healthBefore['control_writes'];
      final writesAfter = healthAfter['control_writes'];
      if (writesBefore is num && writesAfter is num) {
        expect(
          writesAfter - writesBefore,
          startAttempts.length + 1,
          reason:
              'Each authorized start attempt once + one stop; no replay or toggle',
        );
      }
      expect(tester.takeException(), isNull);
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      // No hidden recovery command: on uncertain failure the operator must
      // inspect actual status. Never stop a baseline/user recording in cleanup.
      try {
        await c.setLogging(false);
        final files = store.available ? await store.snapshot() : <File>[];
        final docs = <Map<String, dynamic>>[];
        if (files.isNotEmpty) {
          for (final line in await files[1].readAsLines()) {
            docs.add(jsonDecode(line) as Map<String, dynamic>);
          }
        }
        if (failure == null) {
          expect(docs.any((d) => d['state'] == 'RECORDING'), true);
          expect(
            docs.any(
              (d) =>
                  d['state'] == 'IDLE' &&
                  observed.indexWhere((r) => r['seq'] == d['seq']) >
                      observed.indexWhere((r) => r['state'] == 'RECORDING'),
            ),
            true,
            reason:
                'Logs include actual IDLE after recording; later BOOT_CALIB is legitimate',
          );
          expect(docs.every((d) => d['_source'] == 'ble'), true);
        }
        final report = <String, dynamic>{
          'type': 'recording',
          'test':
              'Physical RV1126B recording through native Android UI and Windows BLE relay',
          'success': failure == null,
          'error': failure?.toString(),
          'recording_confirmed': recordingConfirmed,
          'physical_board': true,
          'physical_address': physicalAddress,
          'direct_android_rf': false,
          'in_app_simulation': c.simulated,
          'synthetic_scenarios': false,
          'start_id': startId,
          'start_attempts': startAttempts,
          'explicit_busy_retry_limit': 3,
          'stop_id': stopId,
          'baseline': baseline,
          'start_result': startResult,
          'stop_result': stopResult,
          'start_status': startRaw,
          'stop_status': stopRaw,
          'bridge_before': healthBefore,
          'bridge_after': healthAfter,
          'phases': phases,
          'records_raw': docs,
          'observed': observed,
          'log_path': store.path,
          'jsonl_rows': docs.length,
          'operator_check_required': failure != null,
          ...metrics(),
        };
        if (store.path != null) {
          await File(
            '${store.path}/recording_report.json',
          ).writeAsString(jsonEncode(report), flush: true);
        }
        await endpoint('report', report: report);
        debugPrint('RV1126_RECORDING_RESULT ${jsonEncode(report)}');
      } finally {
        http.close(force: true);
        c.removeListener(observe);
        await tester.pumpWidget(const SizedBox.shrink());
        await c.shutdown();
        c.dispose();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
