import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/recording_control.dart';
import 'baseline_control_test.dart'
    show baselineControl, baselineReport, baselineWriteId;
import 'dashboard_test.dart' as ui;
import 'fake_transport.dart';

void main() {
  ui.dashboardTestWidgets(
    'baseline confirmation writes op3, native progress saved and repeat',
    (tester) async {
      final transport = FakeTransport()..initialControl = baselineControl();
      final c = await ui.mountDashboard(tester, transport: transport);
      await ui.connectBoard(tester, c);
      await ui.press(tester, ui.keyed('baseline_collect_button'));
      expect(transport.writes, isEmpty);
      expect(find.textContaining('不接触或按压'), findsOneWidget);
      await ui.press(tester, ui.keyed('baseline_confirm_button'));
      expect(transport.writes.single.take(2), [1, 3]);
      expect(ui.keyed('baseline_indicator'), findsOneWidget);
      expect(ui.keyed('record_command_indicator'), findsNothing);
      expect(
        tester.widget<FilledButton>(ui.keyed('record_start_button')).onPressed,
        isNull,
      );
      transport.emitJson(
        sampleStatus(2)
          ..['control'] = baselineControl(
            baseline: baselineReport(busy: true, leftFrames: 4, rightFrames: 7),
          ),
      );
      await tester.pump();
      expect(find.text('4/10 帧'), findsOneWidget);
      expect(find.text('7/10 帧'), findsOneWidget);
      final id = baselineWriteId(transport.writes.single);
      transport.emitJson(
        sampleStatus(3)
          ..['control'] = {
            ...baselineControl(
              baseline: baselineReport(
                leftFrames: 10,
                rightFrames: 10,
                saved: true,
              ),
            ),
            'results': [
              {
                'id': id,
                'action': 'baseline',
                'ok': true,
                'code': 'baseline_saved',
              },
            ],
          },
      );
      await tester.pump();
      expect(find.text('基线已保存'), findsOneWidget);
      expect(find.text('已保存'), findsNWidgets(2));
      expect(ui.keyed('record_command_result'), findsNothing);
      expect(find.text('重新采集基线'), findsOneWidget);
      expect(ui.keyed('baseline_indicator'), findsNothing);
      await ui.press(tester, ui.keyed('baseline_collect_button'));
      await ui.press(tester, ui.keyed('baseline_confirm_button'));
      expect(transport.writes, hasLength(2));
      expect(baselineWriteId(transport.writes.last), isNot(id));
      expect(tester.takeException(), isNull);
    },
  );

  ui.dashboardTestWidgets(
    'baseline all frames without commit displays failure or unknown never saved',
    (tester) async {
      final transport = FakeTransport()..initialControl = baselineControl();
      final c = await ui.mountDashboard(tester, transport: transport);
      await ui.connectBoard(tester, c);
      await ui.press(tester, ui.keyed('baseline_collect_button'));
      await ui.press(tester, ui.keyed('baseline_confirm_button'));
      final id = baselineWriteId(transport.writes.single);
      transport.emitJson(
        sampleStatus(2)
          ..['control'] = {
            ...baselineControl(
              baseline: baselineReport(leftFrames: 10, rightFrames: 10),
            ),
            'results': [
              {
                'id': id,
                'action': 'baseline',
                'ok': false,
                'code': 'baseline_storage_error',
              },
            ],
          },
      );
      await tester.pump();
      expect(find.text('基线保存失败，请检查板端存储'), findsOneWidget);
      expect(find.text('基线已保存'), findsNothing);
      expect(find.text('未采集'), findsNWidgets(2));
      await ui.press(tester, ui.keyed('baseline_collect_button'));
      await ui.press(tester, ui.keyed('baseline_confirm_button'));
      await c.disconnect();
      await tester.pump();
      expect(find.text('执行结果未知 · 不自动重发，请检查板端'), findsOneWidget);
      expect(find.text('基线已保存'), findsNothing);
      expect(transport.writes, hasLength(2));
    },
  );

  ui.dashboardTestWidgets(
    'baseline old board disabled and responsive narrow large text white layout',
    (tester) async {
      final transport = FakeTransport()
        ..initialControl = baselineControl()
        ..initialControl!.remove('adc_baseline');
      final c = await ui.mountDashboard(
        tester,
        transport: transport,
        size: const Size(280, 568),
        textScale: 1.7,
      );
      await ui.connectBoard(tester, c);
      await ui.reveal(tester, ui.keyed('baseline_collect_button'));
      expect(
        tester
            .widget<OutlinedButton>(ui.keyed('baseline_collect_button'))
            .onPressed,
        isNull,
      );
      expect(find.text('此设备暂不支持触觉基线'), findsOneWidget);
      expect(find.text('未采集'), findsNothing);
      transport.emitJson(
        sampleStatus(
          2,
        )..['control'] = baselineControl(baseline: baselineReport(saved: true)),
      );
      await tester.pump();
      await ui.reveal(tester, ui.keyed('baseline_collect_button'));
      await ui.press(tester, ui.keyed('baseline_collect_button'));
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<AlertDialog>(find.byType(AlertDialog)).backgroundColor,
        Colors.white,
      );
      await ui.press(tester, ui.keyed('baseline_confirm_button'));
      expect(tester.takeException(), isNull);
      await ui.reveal(tester, ui.keyed('baseline_status'));
      expect(tester.takeException(), isNull);
      c.commandResult = RecordingCommandResult(
        id: 'test',
        action: 'baseline',
        ok: null,
        message: 'unknown',
      );
      await c.disconnect();
    },
  );
}
