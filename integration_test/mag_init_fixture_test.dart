import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/log_store.dart';

/// Native Android discovery/subscription/notifications, with a hard no-write
/// guard. Even a regressed controller cannot send CONTROL to any peripheral.
class ReadOnlyFixtureTransport extends AndroidBleTransport {
  int controlAttempts = 0;

  @override
  Future<void> writeControl(List<int> value) async {
    controlAttempts++;
    throw StateError('Fixture test must never dispatch a recording command');
  }
}

// Synthetic netsim/Bumble fixture only: NOT real glove/board/RF evidence.
// Parent runs this explicitly on the Android emulator, never a physical phone.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native Android receives synthetic SDK75 gate scenarios safely', (
    tester,
  ) async {
    final transport = ReadOnlyFixtureTransport();
    final c = MonitorController(
      transport: transport,
      logStore: SessionLog(),
      scanDuration: const Duration(seconds: 20),
    );
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    final observed = <Map<String, dynamic>>[];
    final phases = <Map<String, dynamic>>[];
    Object? failure;
    var success = false;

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
      expect(response.statusCode, 200, reason: '$path: $text');
      return jsonDecode(text) as Map<String, dynamic>;
    }

    Future<void> waitFor(bool Function() condition, String label) async {
      final timer = Stopwatch()..start();
      while (!condition() && timer.elapsed < const Duration(seconds: 25)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await tester.pump();
      }
      expect(condition(), true, reason: '$label: ${c.message}');
    }

    Finder keyed(String name) => find.byKey(ValueKey<String>(name));
    String displayed(String key) => tester.widget<Text>(keyed(key)).data!;

    Future<void> assertScenario({
      required String name,
      required String reason,
      required String rightState,
      required int readyCount,
      required int freshCount,
      required bool canRecord,
      required String chinese,
    }) async {
      final previous = c.status?.seq;
      await endpoint('scenario/$name');
      await waitFor(
        () =>
            c.connected &&
            c.statusFresh &&
            c.status?.seq != previous &&
            c.gloveInit.reason == reason &&
            c.gloveInit.right.state == rightState,
        'new native EVENT sequence for $name',
      );
      await tester.pump();
      expect(c.simulated, false);
      expect(c.controlSupported, true);
      expect(c.status!.state, 'IDLE');
      final sender = c.status!.raw['_test_sender'];
      expect(sender, isA<Map>());
      expect((sender as Map)['payload'], 'fixture');
      expect(sender['source'], 'mag-init-fixture');
      expect(c.gloveInit.valid, true);
      expect(c.gloveInit.right.readyCount, readyCount);
      expect(c.gloveInit.right.freshCount, freshCount);
      expect(c.gloveInit.canRecordAt(c.statusElapsed), canRecord);
      expect(c.gloveInit.left.present, false);
      expect(c.gloveInit.left.state, 'absent');
      expect(c.gloveInit.left.ageMs, null);
      if (name == 'mag_unknown') {
        expect(c.gloveInit.right.ageMs, null);
      }
      if (name == 'mag_stale') {
        expect(c.gloveInit.right.ageMs, 6000);
      }
      if (name == 'mag_no_gloves') {
        expect(c.gloveInit.right.present, false);
        expect(c.gloveInit.right.ageMs, null);
      } else {
        expect(c.gloveInit.right.present, true);
      }
      // UI fixture policy must win even for a mathematically ready SDK gate.
      expect(c.canStartRecording, false);
      expect(c.canStopRecording, false);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNull,
      );
      expect(
        tester.widget<OutlinedButton>(keyed('record_stop_button')).onPressed,
        isNull,
      );
      expect(keyed('fixture_warning'), findsOneWidget);
      expect(keyed('glove_init_gate'), findsOneWidget);
      expect(displayed('glove_init_explanation'), contains(chinese));
      expect(
        displayed('glove_init_right'),
        contains('就绪通道 $readyCount / 有效通道 $freshCount'),
      );
      expect(displayed('glove_init_policy'), contains('SDK 阈值 ≥75%'));
      expect(displayed('glove_init_policy'), contains('不固定为 16'));
      // Scroll the actual Chinese panel into view on the native emulator.
      await tester.ensureVisible(keyed('glove_init_explanation'));
      await tester.pump();
      expect(keyed('glove_init_explanation').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await c.startRecording();
      await c.stopRecording();
      expect(c.pendingCommand, isNull);
      expect(c.commandResult, isNull);
      expect(transport.controlAttempts, 0);
      phases.add({
        'scenario': name,
        'seq': c.status!.seq,
        'state': c.status!.state,
        'gate': c.controlReport['glove_init'],
        'gate_can_record': c.gloveInit.canRecordAt(c.statusElapsed),
        'can_start': c.canStartRecording,
        'can_stop': c.canStopRecording,
        'native_control_attempts': transport.controlAttempts,
        'chinese_explanation': displayed('glove_init_explanation'),
        'right_display': displayed('glove_init_right'),
      });
    }

    try {
      await tester.pumpWidget(MonitorApp(controller: c));
      await tester.pump();
      await endpoint('scenario/mag_initializing');
      await c.scan();
      await waitFor(
        () => c.devices.any((d) => d.target),
        'fixture advertisement',
      );
      await c.connect(c.devices.firstWhere((d) => d.target));
      await waitFor(
        () => c.connected && c.status != null,
        'native EVENT stream',
      );
      await assertScenario(
        name: 'mag_initializing',
        reason: 'initializing',
        rightState: 'initializing',
        readyCount: 0,
        freshCount: 16,
        canRecord: false,
        chinese: '初始化中',
      );
      await assertScenario(
        name: 'mag_ready',
        reason: 'ready',
        rightState: 'ready',
        readyCount: 9,
        freshCount: 12,
        canRecord: true,
        chinese: '初始化就绪',
      );
      await assertScenario(
        name: 'mag_stale',
        reason: 'stale',
        rightState: 'stale',
        readyCount: 9,
        freshCount: 12,
        canRecord: false,
        chinese: '状态陈旧',
      );
      await assertScenario(
        name: 'mag_unknown',
        reason: 'unknown',
        rightState: 'unknown',
        readyCount: 0,
        freshCount: 0,
        canRecord: false,
        chinese: '状态未知',
      );
      await assertScenario(
        name: 'mag_no_gloves',
        reason: 'no_gloves',
        rightState: 'absent',
        readyCount: 0,
        freshCount: 0,
        canRecord: true,
        chinese: '允许仅相机录制',
      );
      success = true;
    } catch (e) {
      failure = e;
      rethrow;
    } finally {
      final report = {
        'success': success,
        'error': failure?.toString(),
        'synthetic_fixture': true,
        'direct_android_rf': false,
        'real_upstream_ble': false,
        'native_android_gatt': true,
        'native_control_attempts': transport.controlAttempts,
        'observed': observed,
        'phases': phases,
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
  }, timeout: const Timeout(Duration(minutes: 4)));
}
