// 界面级验证：新增扩展不会把夹爪退回手套门禁，数据页保留episode格式。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/auxiliary/auxiliary_client.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'dashboard_test.dart' as ui;
import 'fake_transport.dart';
import 'mobile_extensions_test.dart' show Wire;

class ExtendedTransport extends FakeTransport implements AuxiliaryBleTransport {
  final wire = Wire();
  @override
  int get safeMtu => wire.safeMtu;
  @override
  Future<void> writeAuxiliary(List<int> value) => wire.writeAuxiliary(value);
  @override
  Future<List<int>> readAuxiliary() => wire.readAuxiliary();
}

void main() {
  ui.dashboardTestWidgets('板端计时、目录设置门禁、数据页查询与完整标记', (tester) async {
    final t = ExtendedTransport();
    final c = await ui.mountDashboard(
      tester,
      transport: t,
      size: const Size(430, 1100),
    );
    await ui.connectBoard(tester, c);
    Map<String, dynamic> status(int seq, String state) => {
      'device': boardName,
      'seq': seq,
      'seq_kind': 'snapshot_revision',
      'runtime_version': 1,
      'roles_version': 1,
      'extensions_version': 1,
      'state': state,
      'state_source': 'runtime',
      'recording_clock_id': 'service-a',
      'elapsed_ms': 15000,
      'current_take': 'episode_001_noproc',
      'next_take': 'episode_002_noproc',
      'path': '/mnt/sdcard/data/episode_001_noproc',
      'output_root': '/mnt/sdcard/data',
      'sd': {'mounted': true, 'writable': true, 'free_bytes': 2000000000},
      'control': {'version': 1, 'supported': true, 'results': <dynamic>[]},
      'devices': {
        'gripper1': {'connected': true, 'ready': true},
        'gripper2': {'connected': true, 'ready': true},
        'ego': {'enabled': false, 'connected': false},
      },
    };
    t.emitJson(status(2, 'COMPLETE'));
    await tester.pump();
    await tester.pump();
    expect(find.text('00:00:15'), findsOneWidget);
    expect(c.canStartRecording, true);
    expect(c.tools.canOperate, true);
    expect(
      tester.widget<TextButton>(ui.keyed('edit_output_directory')).onPressed,
      isNotNull,
    );
    t.wire.reply = {
      'ok': true,
      'data': {
        'version': 1,
        'has_more': false,
        'next_before': null,
        'items': [
          {
            'directory': 'episode_001_noproc',
            'index': 1,
            'duration_ms': 15000,
            'profile': 'grippers',
            'path': '/mnt/sdcard/data/episode_001_noproc',
            'active': false,
            'partial': false,
            'completion': 'complete',
          },
        ],
      },
    };
    await tester.tap(ui.keyed('nav_data'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(find.text('episode_001_noproc'), findsOneWidget);
    expect(find.textContaining('完整结束'), findsOneWidget);
    expect(t.wire.commits, 1);
    expect(t.writes, isEmpty);
    t.emitJson(status(3, 'RECORDING'));
    await tester.pump();
    expect(c.tools.canOperate, false);
    await tester.tap(ui.keyed('nav_status'));
    await tester.pump();
    expect(ui.keyed('edit_output_directory'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
