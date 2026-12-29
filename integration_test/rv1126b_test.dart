import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/log_store.dart';
import 'package:rv1126_monitor/protocol.dart';

const _physicalAddress = '60:48:9C:42:32:C5';
const _httpDeadline = Duration(seconds: 20);

// The Android endpoint is virtual GATT, but its notifications are the original
// physical RV1126B frames. Never enable simulation or change board recordings.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'RV1126B real sensors through Windows BLE exact-frame relay and native Android BLE',
    (tester) async {
      final store = SessionLog();
      final controller = MonitorController(
        transport: AndroidBleTransport(),
        logStore: store,
        scanDuration: const Duration(seconds: 20),
      );
      final http = HttpClient()..connectionTimeout = _httpDeadline;
      final observed = <String, Map<String, dynamic>>{};
      final boundaries = <Map<String, dynamic>>[];
      String identity(Map<String, dynamic> raw) => '${raw['seq']}|${raw['ts']}';
      void observe() {
        final raw = controller.status?.raw;
        if (raw != null) observed[identity(raw)] = Map.of(raw);
      }

      controller.addListener(observe);
      Map<String, dynamic> metrics() => {
        'host_time': DateTime.now().toUtc().toIso8601String(),
        'records': controller.records,
        'frames': controller.frames,
        'bad': controller.badFrames,
        'dropped': controller.droppedMessages,
        'missing': controller.missing,
        'reconnects': controller.reconnects,
        'connected': controller.connected,
        'connecting': controller.connecting,
        'in_app_simulation': controller.simulated,
        'logging': controller.logging,
        'seq': controller.status?.seq,
        'board_ts': controller.status?.raw['ts'],
      };

      Future<Map<String, dynamic>> control(
        String action, {
        Map<String, dynamic>? report,
      }) async {
        return (() async {
          final uri = Uri.parse('http://10.0.2.2:8766/$action');
          final request = report == null
              ? await http.getUrl(uri)
              : await http.postUrl(uri);
          if (report != null) {
            request.headers.contentType = ContentType.json;
            final body = utf8.encode(jsonEncode(report));
            request.contentLength = body.length;
            request.add(body);
          }
          final response = await request.close();
          final body = await utf8.decoder.bind(response).join();
          expect(response.statusCode, 200, reason: '$action: $body');
          return body.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(body) as Map<String, dynamic>;
        })().timeout(_httpDeadline);
      }

      // Real elapsed time, not a long fake-time pump: notifications and the
      // controller's watchdog/retry timers must get a turn every second.
      Future<void> tick() async {
        await Future<void>.delayed(const Duration(seconds: 1));
        await tester.pump();
      }

      Future<void> waitFor(
        bool Function() ready,
        String description, {
        required int seconds,
        Stopwatch? elapsed,
      }) async {
        final clock = elapsed ?? (Stopwatch()..start());
        while (!ready() && clock.elapsed < Duration(seconds: seconds)) {
          await tick();
        }
        expect(
          ready(),
          true,
          reason: '$description within ${seconds}s: ${controller.message}',
        );
        expect(clock.elapsed.inMilliseconds, lessThan((seconds + 1) * 1000));
      }

      void checkHealth(Map<String, dynamic> health) {
        expect(health['physical_connected'], true);
        expect(
          health['physical_address'].toString().toUpperCase(),
          _physicalAddress,
        );
        expect(health['direct_android_rf'], false);
        expect(health['frames_in'], isA<num>());
        expect(health['frames_out'], isA<num>());
        expect(health['queue_drops'], isA<num>());
        expect(health['physical_reconnects'], isA<num>());
      }

      Future<Map<String, dynamic>> matchedBoardRecord() async {
        final clock = Stopwatch()..start();
        Map<String, dynamic>? matched;
        while (matched == null && clock.elapsed < const Duration(seconds: 15)) {
          final health = await control('health');
          checkHealth(health);
          final raw = health['last_record'];
          if (raw is Map<String, dynamic>) {
            expect(raw['seq'], isA<int>());
            expect(raw['ts'], isA<String>());
            expect(raw['device'], 'rv1126_test');
            expect(raw.containsKey('_test_sender'), false);
            // Preserve this snapshot while Android catches up. Comparing
            // unrelated latest records would incorrectly compare temperatures.
            await waitFor(
              () => observed.containsKey(identity(raw)),
              'board seq/timestamp reaches Android',
              seconds: 15,
              elapsed: clock,
            );
            matched = Map.of(raw);
          } else {
            await tick();
          }
        }
        expect(
          matched,
          isNotNull,
          reason: 'Bridge must expose original board JSON',
        );
        return matched!;
      }

      try {
        await tester.pumpWidget(MonitorApp(controller: controller));
        await tester.pump();
        final initialHealth = await control('health');
        checkHealth(initialHealth);
        expect(controller.simulated, false);
        await controller.scan();
        await waitFor(
          () => controller.devices.any((device) => device.target),
          'native Android BLE scan finds rv1126_test service',
          seconds: 20,
        );
        final device = controller.devices.firstWhere((device) => device.target);
        await controller.setLogging(true);
        expect(controller.logging, true, reason: controller.message);
        await controller.connect(device);
        await waitFor(
          () => controller.connected,
          'first physical status',
          seconds: 15,
        );
        expect(controller.status!.raw['device'], 'rv1126_test');
        expect(controller.status!.raw.containsKey('_test_sender'), false);
        expect(controller.simulated, false);
        boundaries.add({'mode': 'native_ble_logging_started', ...metrics()});

        final baselineBoard = await matchedBoardRecord();
        final baselineApp = observed[identity(baselineBoard)]!;
        for (final section in ['camera', 'sd', 'gloves']) {
          expect(
            baselineApp[section],
            equals(baselineBoard[section]),
            reason: section,
          );
        }
        final baseline = BoardStatus.fromJson(baselineApp);
        // Do not assume SD/gloves/camera presence. Render the actual baseline.
        final nav = find.byKey(const ValueKey('nav_status')).first;
        await tester.ensureVisible(nav);
        await tester.tap(nav);
        await tester.pump();
        expect(find.text('设备状态'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('settings_button')));
        await tester.pump(const Duration(milliseconds: 400));
        final details = find.byKey(const ValueKey('details_switch'));
        if (!tester.widget<Switch>(details).value) {
          await tester.tap(details);
          await tester.pump(const Duration(milliseconds: 400));
        }
        await tester.tap(find.byKey(const ValueKey('settings_close_button')));
        await tester.pump(const Duration(milliseconds: 400));
        final serial = text(baseline.camera, 'serial');
        var cameraSerialVisible = false;
        if (baseline.cameraConnected && serial != '—') {
          final serialWidget = find.text(serial).first;
          await tester.ensureVisible(serialWidget);
          await tester.pump();
          expect(serialWidget, findsOneWidget);
          cameraSerialVisible = true;
        }

        final steadyStartHealth = await control('health');
        final steadyStart = metrics();
        final steadyClock = Stopwatch()..start();
        final polls = <Map<String, dynamic>>[];
        var lastCount = controller.records;
        var lastProgress = Duration.zero;
        var maxGapMs = 0;
        while (steadyClock.elapsed < const Duration(seconds: 60)) {
          await tick();
          expect(controller.connected, true, reason: controller.message);
          expect(controller.simulated, false);
          if (controller.records > lastCount) {
            final gap = (steadyClock.elapsed - lastProgress).inMilliseconds;
            if (gap > maxGapMs) maxGapMs = gap;
            lastProgress = steadyClock.elapsed;
            lastCount = controller.records;
          }
          expect(
            (steadyClock.elapsed - lastProgress).inMilliseconds,
            lessThanOrEqualTo(3000),
            reason: 'Steady stream must not stall for more than three seconds',
          );
          polls.add({
            'elapsed_ms': steadyClock.elapsedMilliseconds,
            ...metrics(),
          });
        }
        steadyClock.stop();
        final steadyEnd = metrics();
        final steadyEndHealth = await control('health');
        expect(
          controller.records - (steadyStart['records'] as int),
          greaterThanOrEqualTo(55),
        );
        expect(controller.frames, greaterThan(steadyStart['frames'] as int));
        expect(
          controller.badFrames,
          0,
          reason: 'No malformed frames before physical drops',
        );
        expect(controller.badFrames - (steadyStart['bad'] as int), 0);
        expect(controller.droppedMessages - (steadyStart['dropped'] as int), 0);
        expect(controller.missing - (steadyStart['missing'] as int), 0);
        expect(controller.reconnects, steadyStart['reconnects']);
        expect(
          steadyEndHealth['queue_drops'],
          steadyStartHealth['queue_drops'],
        );
        boundaries.add({'mode': 'steady_stream_complete', ...steadyEnd});

        Future<Map<String, dynamic>> recover(String action, int bound) async {
          final before = metrics();
          final healthBefore = await control('health');
          final clock = Stopwatch()..start();
          final actionResult = await control(action);
          await waitFor(
            () =>
                controller.connected &&
                controller.reconnects > (before['reconnects'] as int) &&
                controller.records > (before['records'] as int),
            '$action automatic app reconnection and fresh status',
            seconds: bound,
            elapsed: clock,
          );
          clock.stop();
          final healthAfter = await control('health');
          checkHealth(healthAfter);
          expect(
            healthAfter['physical_reconnects'] as num,
            greaterThan(healthBefore['physical_reconnects'] as num),
            reason: '$action must reconnect the actual Windows BLE link',
          );
          final board = await matchedBoardRecord();
          final evidence = <String, dynamic>{
            'mode': action,
            'bound_seconds': bound,
            'recovery_ms': clock.elapsedMilliseconds,
            'before': before,
            'after': metrics(),
            'bridge_before': healthBefore,
            'bridge_after': healthAfter,
            'action_result': actionResult,
            'matched_board_record': board,
            // Daemon restart may reset seq: no monotonicity across this boundary.
            'sequence_reset_accepted': action == 'board-restart',
          };
          boundaries.add(evidence);
          return evidence;
        }

        await recover('drop', 35);
        await recover('board-restart', 45);
        // Partial records/sequence gaps during physical drops are legitimate;
        // strict zero-loss assertions apply only to the earlier steady interval.
        await controller.disconnect();
        final manual = metrics();
        for (var second = 0; second < 3; second++) {
          await tick();
          expect(controller.connected, false);
          expect(controller.connecting, false);
          expect(controller.phase, '未连接');
          expect(controller.reconnects, manual['reconnects']);
          expect(controller.records, manual['records']);
        }
        boundaries.add({'mode': 'manual_disconnect_no_retry_3s', ...metrics()});
        await controller.connect(device);
        await waitFor(
          () => controller.connected,
          'manual reconnect',
          seconds: 15,
        );
        final reconnectCount = controller.records;
        await waitFor(
          () => controller.records >= reconnectCount + 3,
          'manual reconnect continues real stream',
          seconds: 10,
        );
        boundaries.add({'mode': 'manual_reconnect', ...metrics()});
        await controller.setLogging(false);
        expect(controller.logging, false);
        boundaries.add({'mode': 'logging_off_snapshot', ...metrics()});
        final files = await store.snapshot();
        final csv = await files[0].readAsString();
        final jsonl = await files[1].readAsLines();
        final docs = jsonl
            .map((line) => jsonDecode(line) as Map<String, dynamic>)
            .toList();
        final csvRows = _csvRows(csv);
        expect(csvFields.length, 29);
        expect(csvRows.first, csvFields);
        expect(csvRows.length - 1, docs.length);
        expect(docs.length, greaterThanOrEqualTo(60));
        expect(csvRows.every((row) => row.length == 29), true);
        for (var i = 0; i < docs.length; i++) {
          final doc = docs[i];
          expect(doc['device'], 'rv1126_test');
          expect(doc.containsKey('_test_sender'), false);
          expect(doc['_source'], 'ble');
          expect(doc['_host_time'], isA<String>());
          final hostTime = DateTime.parse(doc['_host_time'] as String);
          final raw = Map<String, dynamic>.of(doc)
            ..remove('_host_time')
            ..remove('_source');
          expect(
            raw,
            observed[identity(raw)],
            reason: 'JSONL preserves original BLE JSON',
          );
          final fields = flattenStatus(BoardStatus.fromJson(raw), hostTime);
          expect(
            csvRows[i + 1],
            csvFields.map((key) => fields[key]?.toString() ?? '').toList(),
            reason: 'CSV row ${i + 1} matches its JSONL original',
          );
        }
        final health = await control('health');
        checkHealth(health);
        final report = <String, dynamic>{
          'test':
              'RV1126B real sensors + Windows exact-frame BLE relay + AndroidBleTransport',
          'physical_board': true,
          'physical_address': _physicalAddress,
          'android_device': 'emulator',
          'direct_android_rf': false,
          'in_app_simulation': controller.simulated,
          'synthetic_scenarios': false,
          'remote_recording_commands_sent': false,
          'target': device.id,
          ...metrics(),
          'baseline_board': baselineBoard,
          'baseline_android': baselineApp,
          'camera_serial_ui_verified': cameraSerialVisible,
          'steady': {
            'elapsed_ms': steadyClock.elapsedMilliseconds,
            'max_observed_progress_gap_ms': maxGapMs,
            'before': steadyStart,
            'after': steadyEnd,
            'bridge_before': steadyStartHealth,
            'bridge_after': steadyEndHealth,
            'polls': polls,
          },
          'mode_boundaries': boundaries,
          'csv_columns': 29,
          'csv_rows': csvRows.length - 1,
          'jsonl_rows': docs.length,
          'log_path': store.path,
          'bridge': health,
          'csv': csv,
          'records_raw': docs,
        };
        await control('report', report: report);
        debugPrint(
          'RV1126B_APP_RESULT ${jsonEncode({'physical_address': _physicalAddress, 'direct_android_rf': false, 'csv_rows': docs.length, 'steady_elapsed_ms': steadyClock.elapsedMilliseconds, 'steady_records': (steadyEnd['records'] as int) - (steadyStart['records'] as int), ...metrics()})}',
        );
        expect(tester.takeException(), isNull);
      } finally {
        http.close(force: true);
        controller.removeListener(observe);
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.shutdown();
        controller.dispose();
      }
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}

// RFC 4180 parser: commas/newlines inside quoted sensor strings are not columns
// or records. The logger writes a BOM and CRLF record separators.
List<List<String>> _csvRows(String value) {
  final input = value.startsWith('\uFEFF') ? value.substring(1) : value;
  final rows = <List<String>>[];
  var row = <String>[];
  var field = StringBuffer();
  var quoted = false;
  for (var i = 0; i < input.length; i++) {
    final char = input[i];
    if (char == '"') {
      if (quoted && i + 1 < input.length && input[i + 1] == '"') {
        field.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (!quoted && char == ',') {
      row.add(field.toString());
      field = StringBuffer();
    } else if (!quoted && (char == '\r' || char == '\n')) {
      row.add(field.toString());
      rows.add(row);
      row = <String>[];
      field = StringBuffer();
      if (char == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
    } else {
      field.write(char);
    }
  }
  expect(quoted, false, reason: 'CSV must not end inside a quoted field');
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}
