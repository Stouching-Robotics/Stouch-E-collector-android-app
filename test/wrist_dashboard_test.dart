import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:rv1126_monitor/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/auxiliary/auxiliary_client.dart';
import 'package:rv1126_monitor/glove_init.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/preview/preview_view.dart';
import 'dashboard_test.dart' as ui;
import 'fake_transport.dart';
import 'preview_hierarchy_test.dart' show PreviewSpy;

class WristTransport extends FakeTransport implements AuxiliaryBleTransport {
  @override
  int get safeMtu => 517;
  @override
  Future<void> writeAuxiliary(List<int> value) async {}
  @override
  Future<List<int>> readAuxiliary() async => [];
}

Map<String, dynamic> wristStatus(int seq, {bool ready = true}) {
  final hands = sampleGloveInit();
  if (!ready) {
    hands['can_record'] = false;
    hands['reason'] = 'initializing';
    (hands['left'] as Map).addAll(<String, dynamic>{
      'ready': false,
      'state': 'initializing',
      'ready_count': 4,
    });
  }
  return {
    'device': boardName,
    'seq': seq,
    'state': 'IDLE',
    'selected_profile': 'ego_glove_wrist',
    'sd': {'mounted': true},
    'preview_version': 2,
    'components': {
      'ego/yctc': {'connected': true, 'ready': true},
      for (final i in [1, 2])
        'hand_rgb$i/rgb': {'connected': true, 'ready': true},
    },
    'camera': {'connected': true},
    'gloves': {
      'connected': 2,
      'left': {'connected': true},
      'right': {'connected': true},
    },
    'control': {
      'supported': true,
      'version': 1,
      'profiles': true,
      'legacy_preview': true,
      'glove_init': hands,
      'results': [],
    },
    'recording_options': [
      {'id': 'ego', 'title': '单 ego', 'ready': true},
      {'id': 'ego_glove', 'title': 'ego＋手套', 'ready': ready},
      {'id': 'ego_glove_wrist', 'title': 'ego＋手套＋腕部', 'ready': ready},
    ],
  };
}

void main() {
  ui.dashboardTestWidgets('准备时显示初始化，启动录制保存阶段收起选择和通道信息', (t) async {
    final wire = WristTransport();
    final c = await ui.mountDashboard(
      t,
      transport: wire,
      size: const Size(430, 1200),
    );
    await ui.connectBoard(t, c);
    wire.emitJson(wristStatus(2));
    await t.pump();
    await t.pump();
    expect(find.text('手套磁力计初始化'), findsOneWidget);
    var seq = 3;
    for (final state in ['ARMING', 'RECORDING', 'FLUSHING']) {
      wire.emitJson(wristStatus(seq++)..['state'] = state);
      await t.pump();
      expect(find.text('录制类型'), findsNothing);
      expect(ui.keyed('record_mode_wrist'), findsNothing);
      expect(find.text('手套磁力计初始化'), findsNothing);
      expect(find.textContaining('就绪通道'), findsNothing);
      expect(ui.keyed('preview_expansion'), findsNothing);
      expect(ui.keyed('edit_output_directory'), findsNothing);
      expect(ui.keyed('record_start_button'), findsNothing);
      expect(ui.keyed('record_stop_button'), findsOneWidget);
      expect(ui.keyed('active_recording_profile'), findsOneWidget);
    }
    wire.emitJson(wristStatus(seq));
    await t.pump();
    expect(find.text('手套磁力计初始化'), findsOneWidget);
    expect(ui.keyed('record_mode_wrist'), findsOneWidget);
    expect(ui.keyed('record_start_button'), findsOneWidget);
  });
  ui.dashboardTestWidgets('腕部模式显示手套初始化及三路预览，不落入夹爪页面', (t) async {
    final wire = WristTransport();
    final c = await ui.mountDashboard(
      t,
      transport: wire,
      size: const Size(430, 1200),
    );
    await ui.connectBoard(t, c);
    wire.emitJson(wristStatus(2, ready: false));
    await t.pump();
    await t.pump();
    expect(c.selectedProfileCategory, 'wrist');
    expect(find.text('手套磁力计初始化'), findsOneWidget);
    expect(find.textContaining('就绪通道 4 / 有效通道 16'), findsOneWidget);
    expect(find.text('夹爪1'), findsNothing);
    expect(find.text('夹爪2'), findsNothing);
    expect(c.canStartRecording, isFalse);
    wire.emitJson(wristStatus(3));
    await t.pump();
    expect(find.textContaining('就绪通道 12 / 有效通道 16'), findsNWidgets(2));
    await ui.reveal(t, ui.keyed('preview_expansion'));
    await t.tap(ui.keyed('preview_expansion'));
    await t.pump(const Duration(milliseconds: 300));
    for (final group in ['ego', 'hand_rgb1', 'hand_rgb2']) {
      expect(ui.keyed('preview_group_$group'), findsOneWidget);
    }
    expect(ui.keyed('preview_group_gripper1'), findsNothing);
    expect(ui.keyed('preview_group_gripper2'), findsNothing);
    c.chooseRecordingCategory('gloves');
    await t.pump();
    expect(find.text('手套磁力计初始化'), findsOneWidget);
    expect(ui.keyed('preview_group_hand_rgb1'), findsNothing);
  });

  testWidgets('两路腕部只有 RGB 选项，取图目标不串路，选择本身不取图', (t) async {
    final tools = PreviewSpy();
    addTearDown(tools.dispose);
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: PreviewPanel(
              tools: tools,
              status: wristStatus(2),
              allowedGroups: const ['ego', 'hand_rgb1', 'hand_rgb2'],
            ),
          ),
        ),
      ),
    );
    for (final group in ['hand_rgb1', 'hand_rgb2']) {
      await t.tap(ui.keyed('preview_group_$group'));
      await t.pump();
      expect(ui.keyed('preview_camera_rgb'), findsOneWidget);
      expect(ui.keyed('preview_camera_yctc'), findsNothing);
      expect(ui.keyed('preview_camera_tactile_left'), findsNothing);
      await t.tap(ui.keyed('capture_preview'));
      await t.pump();
    }
    expect(tools.requests, ['hand_rgb1.rgb', 'hand_rgb2.rgb']);
    await t.tap(ui.keyed('preview_group_ego'));
    await t.pump();
    expect(find.byType(Image), findsNothing);
    await t.tap(ui.keyed('capture_preview'));
    await t.pump();
    expect(tools.requests.last, 'ego.yctc');
  });

  ui.dashboardTestWidgets('ego＋腕部模式无手套可直接录制，隐藏手套初始化并支持三路预览', (t) async {
    final wire = WristTransport();
    final c = await ui.mountDashboard(
      t,
      transport: wire,
      size: const Size(430, 1200),
    );
    await ui.connectBoard(t, c);
    final noGloves = {
      'version': 1,
      'can_record': false,
      'reason': 'no_gloves',
      'left': {'present': false, 'ready': false, 'state': 'absent'},
      'right': {'present': false, 'ready': false, 'state': 'absent'},
    };
    wire.emitJson({
      'device': boardName,
      'seq': 2,
      'state': 'IDLE',
      'selected_profile': 'ego_wrist',
      'sd': {'mounted': true},
      'preview_version': 2,
      'components': {
        'ego/yctc': {'connected': true, 'ready': true, 'state': 'ready'},
        'hand_rgb1/rgb': {'connected': true, 'ready': true, 'state': 'ready'},
        'hand_rgb2/rgb': {'connected': true, 'ready': true, 'state': 'ready'},
      },
      'camera': {'connected': true},
      'control': {
        'supported': true,
        'version': 1,
        'profiles': true,
        'legacy_preview': true,
        'glove_init': noGloves,
        'results': [],
      },
      'recording_options': [
        {'id': 'ego', 'title': '单 ego', 'ready': true},
        {'id': 'ego_wrist', 'title': 'ego＋腕部', 'ready': true},
      ],
    });
    await t.pump();
    await t.pump();
    expect(c.selectedProfileCategory, 'ego_wrist');
    expect(c.selectedProfile, 'ego_wrist');
    expect(ui.keyed('record_mode_ego_wrist'), findsOneWidget);
    expect(find.text('双腕部已就绪'), findsOneWidget);
    expect(find.text('手套磁力计初始化'), findsNothing);
    expect(ui.keyed('camera_status_glove_left'), findsNothing);
    expect(ui.keyed('camera_status_glove_right'), findsNothing);
    expect(ui.keyed('camera_status_hand_rgb1'), findsOneWidget);
    expect(ui.keyed('camera_status_hand_rgb2'), findsOneWidget);
    expect(c.canStartRecording, isTrue);

    await ui.reveal(t, ui.keyed('preview_expansion'));
    await t.tap(ui.keyed('preview_expansion'));
    await t.pump(const Duration(milliseconds: 300));
    for (final group in ['ego', 'hand_rgb1', 'hand_rgb2']) {
      expect(ui.keyed('preview_group_$group'), findsOneWidget);
    }

    final startFuture = c.startRecording();
    await t.pump();
    expect(wire.writes.last[0], 2);
    expect(wire.writes.last[1], 1);
    expect(wire.writes.last.last, 8);
    wire.emitJson({
      'device': boardName,
      'seq': 3,
      'state': 'RECORDING',
      'selected_profile': 'ego_wrist',
      'sd': {'mounted': true},
      'components': {
        'ego/yctc': {'connected': true, 'ready': true, 'state': 'recording'},
        'hand_rgb1/rgb': {
          'connected': true,
          'ready': true,
          'state': 'recording',
        },
        'hand_rgb2/rgb': {
          'connected': true,
          'ready': true,
          'state': 'recording',
        },
      },
      'control': {
        'supported': true,
        'version': 1,
        'profiles': true,
        'glove_init': noGloves,
        'results': [
          {
            'id': c.pendingCommand!.id,
            'action': 'start',
            'ok': true,
            'code': 'started',
            'state': 'RECORDING',
          },
        ],
      },
      'recording_options': [
        {'id': 'ego', 'title': '单 ego', 'ready': true},
        {'id': 'ego_wrist', 'title': 'ego＋腕部', 'ready': true},
      ],
    });
    await t.pump();
    await startFuture;
    await t.pump();
    expect(find.text('腕部相机1 · 录制中'), findsOneWidget);
  });
}
