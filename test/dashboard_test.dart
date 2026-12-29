import 'package:rv1126_monitor/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/app_preferences.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/log_store.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/glove_init.dart';
import 'package:rv1126_monitor/recording_control.dart';

import 'fake_transport.dart';

Finder keyed(String key) => find.byKey(ValueKey<String>(key));

final _controllers = <MonitorController>[];
final _preferences = <AppPreferences>[];
const board = NearbyDevice(
  id: 'board',
  name: boardName,
  rssi: -50,
  target: true,
);

/// Exercises actions without filesystem/share plugins; SessionLog itself has
/// separate filesystem tests. The dashboard must invoke the public API.
class TestLog extends SessionLog {
  int starts = 0, stops = 0, exports = 0, appends = 0;
  @override
  String? get path => starts > 0 ? '/local/sessions/BLE_session' : null;
  @override
  Future<void> start(bool simulated) async {
    starts++;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> append(
    BoardStatus status,
    DateTime received,
    bool simulated,
  ) async {
    appends++;
  }

  @override
  Future<void> export() async {
    exports++;
  }
}

void dashboardTestWidgets(
  String description,
  Future<void> Function(WidgetTester) body,
) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final controller in _controllers) {
        var finished = false;
        controller.shutdown().then((_) => finished = true);
        for (var tick = 0; tick < 30 && !finished; tick++) {
          await tester.pump(const Duration(milliseconds: 1));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
        expect(finished, isTrue, reason: 'controller shutdown must finish');
        controller.dispose();
      }
      for (final prefs in _preferences) {
        prefs.dispose();
      }
      _controllers.clear();
      _preferences.clear();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    }
  });
}

Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> press(WidgetTester tester, Finder finder) async {
  await reveal(tester, finder);
  await tester.tap(finder);
  // Progress animations and the controller clock intentionally never settle.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<MonitorController> mountDashboard(
  WidgetTester tester, {
  Size size = const Size(320, 568),
  double textScale = 1,
  FakeTransport? transport,
  TestLog? log,
  AppPreferences? prefs,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  final controller = MonitorController(
    transport: transport ?? FakeTransport(),
    logStore: log ?? TestLog(),
    simulationInterval: const Duration(hours: 1),
    scanDuration: const Duration(hours: 1),
    retryDelay: const Duration(hours: 1),
  );
  final preferences =
      prefs ?? AppPreferences(persist: false, language: AppLanguage.chinese);
  _controllers.add(controller);
  _preferences.add(preferences);
  await tester.pumpWidget(
    MonitorApp(controller: controller, prefs: preferences),
  );
  await tester.pump();
  return controller;
}

Future<void> connectBoard(
  WidgetTester tester,
  MonitorController controller,
) async {
  await controller.connect(board);
  await tester.pump();
}

Future<void> details(WidgetTester tester, {bool enabled = true}) async {
  await press(tester, keyed('settings_button'));
  final toggle = tester.widget<Switch>(keyed('details_switch'));
  if (toggle.value != enabled) await press(tester, keyed('details_switch'));
  await press(tester, keyed('settings_close_button'));
}

Map<String, dynamic> controlStatus(int seq, {bool recording = false}) => {
  ...sampleStatus(seq, scenario: recording ? 'recording' : 'normal'),
  'current_take': '000007',
  'path': '/mnt/sdcard/000007',
  'selected_profile': 'gloves',
  'control': {
    'supported': true,
    'version': 1,
    'glove_init': sampleGloveInit(),
    'current_take': 7,
    'path': '/mnt/sdcard/000007',
    'last_error': null,
    'results': <Map<String, dynamic>>[],
  },
};

void main() {
  dashboardTestWidgets(
    'finished light dashboard starts on compact collection page without demo entry',
    (tester) async {
      await mountDashboard(tester);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );
      expect(
        Theme.of(tester.element(keyed('settings_button'))).brightness,
        Brightness.light,
      );
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor ??
            Theme.of(
              tester.element(find.byType(Scaffold)),
            ).scaffoldBackgroundColor,
        Colors.white,
      );
      expect(find.text('RV1126 设备监控'), findsNothing);
      expect(find.text('离线模拟'), findsNothing);
      expect(find.text('离线演示'), findsNothing);
      for (final key in [
        'mode_switch',
        'scenario_dropdown',
        'drop_button',
        'details_switch',
        'reconnect_switch',
        'scan_button',
      ]) {
        expect(keyed(key), findsNothing);
      }
      expect(find.text('尚未收到状态'), findsOneWidget);
      expect(find.text('采集编号'), findsOneWidget);
      expect(find.text('SD 可用'), findsOneWidget);
      expect(find.text('尚未检测'), findsOneWidget);
      expect(keyed('record_public_control_notice'), findsNothing);
      // Compact initial screen exposes both recording actions without scrolling.
      expect(
        tester.getRect(keyed('record_start_button')).bottom,
        lessThan(480),
      );
      expect(tester.getRect(keyed('record_stop_button')).bottom, lessThan(480));
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'real BLE scan filters 104 unrelated devices, connects and disconnects by stable keys',
    (tester) async {
      final transport = FakeTransport();
      final controller = await mountDashboard(tester, transport: transport);
      await press(tester, keyed('nav_devices'));
      expect(keyed('record_start_button'), findsNothing);
      await press(tester, keyed('scan_button'));
      expect(controller.scanning, isTrue);
      for (var i = 0; i < 104; i++) {
        transport.scanned.add(
          NearbyDevice(
            id: 'other$i',
            name: '附近无关设备$i',
            rssi: -40,
            target: false,
          ),
        );
      }
      transport.scanned.add(board);
      await tester.pump();
      expect(controller.devices, hasLength(105));
      expect(find.textContaining('附近无关设备'), findsNothing);
      expect(find.text('可连接设备 · 1'), findsOneWidget);
      await press(tester, keyed('connect_board'));
      for (var tick = 0; tick < 20 && controller.connecting; tick++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }
      expect(controller.connected, isTrue);
      expect(controller.simulated, isFalse);
      expect(transport.connects, 1);
      await press(tester, keyed('nav_status'));
      expect(find.text('93.60 GB'), findsOneWidget);
      expect(find.text('IDLE'), findsNothing);
      expect(find.text('待机'), findsOneWidget);
      expect(find.text('相机序列号'), findsNothing);
      await press(tester, keyed('nav_devices'));
      await press(tester, keyed('disconnect_button'));
      expect(controller.connected, isFalse);
      expect(controller.connecting, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'settings toggles details via preferences, reconnect and small public risk only in settings',
    (tester) async {
      final prefs = AppPreferences(
        persist: false,
        language: AppLanguage.chinese,
      );
      final controller = await mountDashboard(tester, prefs: prefs);
      await connectBoard(tester, controller);
      expect(find.text('相机序列号'), findsNothing);
      await press(tester, keyed('settings_button'));
      expect(tester.widget<Switch>(keyed('details_switch')).value, isFalse);
      expect(keyed('record_public_control_notice'), findsOneWidget);
      expect(
        tester.widget<TrText>(keyed('record_public_control_notice')).data,
        contains('附近任何连接到此板的设备'),
      );
      await press(tester, keyed('details_switch'));
      expect(prefs.detailedInformation, isTrue);
      await press(tester, keyed('reconnect_switch'));
      expect(controller.autoReconnect, isFalse);
      await press(tester, keyed('settings_close_button'));
      expect(keyed('record_public_control_notice'), findsNothing);
      expect(find.text('手套录制'), findsOneWidget);
      expect(find.text('夹爪录制'), findsNothing);
      expect(find.text('SD 存储'), findsOneWidget);
      expect(find.text('异常帧'), findsOneWidget);
      expect(find.text('重连次数'), findsOneWidget);
      await press(tester, keyed('nav_logs'));
      expect(find.text('SD 存储'), findsNothing); // only active page exists
      await press(tester, keyed('nav_status'));
      expect(find.text('SD 存储'), findsOneWidget);
      await details(tester, enabled: false);
      expect(prefs.detailedInformation, isFalse);
      for (final label in ['SD 设备', '挂载点', '文件系统', '完整录制路径', '接收序列', '异常帧']) {
        expect(find.text(label), findsNothing);
      }
      // The Dashboard did not dispose the injected controller/preferences.
      await tester.pumpWidget(const SizedBox.shrink());
      await prefs.setDetailedInformation(true);
      expect(prefs.detailedInformation, isTrue);
      controller.setAutoReconnect(true);
      expect(controller.autoReconnect, isTrue);
    },
  );

  dashboardTestWidgets(
    'stale and disconnected snapshots are explicitly cached and missing SD never invents capacity',
    (tester) async {
      final transport = FakeTransport()
        ..initialControl = {
          'supported': true,
          'version': 1,
          'glove_init': sampleGloveInit(),
          'results': [],
        };
      final controller = await mountDashboard(tester, transport: transport);
      await connectBoard(tester, controller);
      transport.emitJson({
        ...controlStatus(2),
        'sd': {'mounted': false, 'free_gb': 93.6, 'total_gb': 127.86},
        'camera': {'connected': false},
        'devices': {
          'ego': {'connected': false},
          'gripper1': {},
          'gripper2': {'connected': false},
        },
        'gloves': {
          'left': <String, dynamic>{},
          'right': {'connected': false},
        },
      });
      await tester.pump();
      expect(find.text('未挂载'), findsOneWidget);
      expect(find.text('93.60 GB'), findsNothing);
      expect(find.text('127.86 GB'), findsNothing);
      transport.emitJson({
        'device': boardName,
        'seq': 3,
        'state': 'FUTURE_STATE',
      });
      await tester.pump();
      expect(find.text('未识别的录制状态'), findsOneWidget);
      expect(find.text('FUTURE_STATE'), findsNothing);
      expect(find.text('等待板端识别设备。'), findsOneWidget);
      controller.lastReceived = DateTime.now().subtract(
        const Duration(seconds: 5),
      );
      controller.setAutoReconnect(false);
      await tester.pump();
      expect(find.text('状态已过期 · 以下为缓存状态'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNull,
      );
      await controller.disconnect();
      await tester.pump();
      expect(find.text('连接已断开 · 以下为缓存状态'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'fixture and internal simulation warn succinctly and never enable recording controls',
    (tester) async {
      final transport = FakeTransport()
        ..initialControl = {
          'supported': true,
          'version': 1,
          'glove_init': sampleGloveInit(),
          'results': [],
        };
      final controller = await mountDashboard(tester, transport: transport);
      await connectBoard(tester, controller);
      transport.emitJson({
        ...controlStatus(2),
        '_test_sender': {'payload': 'fixture'},
      });
      await tester.pump();
      expect(controller.simulated, isFalse);
      expect(keyed('fixture_warning'), findsOneWidget);
      expect(find.textContaining('非真实外设状态'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNull,
      );
      expect(
        tester.widget<OutlinedButton>(keyed('record_stop_button')).onPressed,
        isNull,
      );
      transport.emitJson(controlStatus(3));
      await tester.pump();
      expect(keyed('fixture_warning'), findsNothing);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNotNull,
      );
      // Simulation is accessible only through the test/controller, never the UI.
      await controller.setSimulated(true);
      await controller.scan();
      await controller.connect(controller.devices.first);
      await tester.pump();
      expect(find.textContaining('模拟数据 · 非真实设备'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNull,
      );
      expect(transport.writes, isEmpty);
      expect(keyed('mode_switch'), findsNothing);
    },
  );

  dashboardTestWidgets(
    'matched start/stop, pending and persistent result honor actual state without raw codes by default',
    (tester) async {
      final transport = FakeTransport()
        ..initialControl = {
          'supported': true,
          'version': 1,
          'glove_init': sampleGloveInit(),
          'results': [],
        };
      final controller = await mountDashboard(tester, transport: transport);
      await connectBoard(tester, controller);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNotNull,
      );
      expect(
        tester.widget<OutlinedButton>(keyed('record_stop_button')).onPressed,
        isNull,
      );
      await press(tester, keyed('record_start_button'));
      expect(controller.commandPending, isTrue);
      expect(keyed('record_command_indicator'), findsOneWidget);
      expect(keyed('record_start_button'), findsNothing);
      expect(
        tester.widget<OutlinedButton>(keyed('record_stop_button')).onPressed,
        isNull,
      );
      expect(transport.writes, hasLength(1));
      final startId = controller.pendingCommand!.id;
      var record = controlStatus(2, recording: true);
      (record['control'] as Map)['results'] = [
        {'id': 'unmatched', 'action': 'start', 'ok': true},
      ];
      transport.emitJson(record);
      await tester.pump();
      expect(keyed('record_command_indicator'), findsOneWidget);
      record = controlStatus(3, recording: true);
      (record['control'] as Map)['results'] = [
        {
          'id': startId,
          'action': 'start',
          'ok': true,
          'code': 'ok',
          'current_take': 7,
          'path': '/mnt/sdcard/000007',
        },
      ];
      transport.emitJson(record);
      await tester.pump();
      expect(keyed('record_command_indicator'), findsNothing);
      expect(find.text('开始录制已确认'), findsOneWidget);
      expect(keyed('record_command_result'), findsOneWidget);
      expect(find.text('/mnt/sdcard/000007'), findsNothing);
      expect(find.text('000007'), findsNWidgets(2));
      expect(find.text(startId), findsNothing);
      expect(
        tester.widget<OutlinedButton>(keyed('record_stop_button')).onPressed,
        isNotNull,
      );
      await press(tester, keyed('record_stop_button'));
      expect(transport.writes, hasLength(2));
      expect(
        controller.status?.state,
        'RECORDING',
      ); // no optimistic state change
      final stopId = controller.pendingCommand!.id;
      record = controlStatus(4);
      (record['control'] as Map)['results'] = [
        {'id': stopId, 'action': 'stop', 'ok': true, 'code': 'stopped'},
      ];
      transport.emitJson(record);
      await tester.pump();
      expect(find.text('停止录制已确认'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNotNull,
      );
      expect(
        tester.widget<OutlinedButton>(keyed('record_stop_button')).onPressed,
        isNull,
      );
      record = controlStatus(5);
      (record['control'] as Map)['last_error'] = 'sd_error';
      transport.emitJson(record);
      await tester.pump();
      expect(keyed('record_command_result'), findsOneWidget);
      expect(find.text('sd_error'), findsNothing);
      expect(find.text('采集异常，请查看日志或详细信息'), findsOneWidget);
      await details(tester);
      expect(find.text('sd_error'), findsOneWidget);
      expect(find.text(stopId), findsOneWidget);
      expect(find.text('/mnt/sdcard/000007'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'write failure reports unknown outcome rather than false success, logs retain full technical error',
    (tester) async {
      final transport = FakeTransport()
        ..initialControl = {
          'supported': true,
          'version': 1,
          'glove_init': sampleGloveInit(),
          'results': [],
        }
        ..writeError = StateError('ATT_FAILURE_very_technical');
      final controller = await mountDashboard(tester, transport: transport);
      await connectBoard(tester, controller);
      await press(tester, keyed('record_start_button'));
      expect(keyed('record_command_indicator'), findsNothing);
      expect(find.textContaining('执行结果未知'), findsOneWidget);
      expect(find.textContaining('ATT_FAILURE_very_technical'), findsNothing);
      await press(tester, keyed('nav_logs'));
      expect(find.textContaining('ATT_FAILURE_very_technical'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'native timeout stays unknown even with false result and whitespace errors stay silent',
    (tester) async {
      final transport = FakeTransport();
      final controller = await mountDashboard(tester, transport: transport);
      await connectBoard(tester, controller);
      final record = controlStatus(2);
      (record['control'] as Map)['last_error'] = '   ';
      transport.emitJson(record);
      await tester.pump();
      expect(find.text('采集异常，请查看日志或详细信息'), findsNothing);
      controller.commandResult = RecordingCommandResult(
        id: 'timeout-id',
        action: 'start',
        ok: false,
        code: 'timeout',
        message: '采集确认超时',
      );
      controller.setAutoReconnect(false);
      await tester.pump();
      expect(find.text('执行结果未知 · 请检查实际状态，不自动重发'), findsOneWidget);
      expect(find.text('录制指令失败，请查看详细信息'), findsNothing);
      await press(tester, keyed('nav_logs'));
      expect(find.textContaining('采集错误：'), findsNothing);
    },
  );

  dashboardTestWidgets(
    'logging and CSV JSONL export invoke controller safely and only render active page',
    (tester) async {
      final log = TestLog();
      final transport = FakeTransport();
      final controller = await mountDashboard(
        tester,
        transport: transport,
        log: log,
      );
      await connectBoard(tester, controller);
      await press(tester, keyed('nav_logs'));
      expect(keyed('record_start_button'), findsNothing);
      expect(find.text('最近事件'), findsOneWidget);
      await press(tester, keyed('logging_switch'));
      expect(controller.logging, isTrue);
      expect(log.starts, 1);
      transport.emit(2);
      await tester.pump();
      expect(log.appends, 1);
      await press(tester, keyed('export_button'));
      expect(log.exports, 1);
      await press(tester, keyed('logging_switch'));
      expect(controller.logging, isFalse);
      expect(log.stops, 1);
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'permission denial is actionable and concise; raw errors appear only in details or logs',
    (tester) async {
      final transport = FakeTransport()..failPrepare = true;
      final controller = await mountDashboard(tester, transport: transport);
      await press(tester, keyed('nav_devices'));
      await press(tester, keyed('scan_button'));
      expect(controller.scanning, isFalse);
      expect(find.textContaining('permission denied'), findsNothing);
      expect(find.text('请在系统设置中允许附近设备 / 蓝牙权限后重试'), findsOneWidget);
      expect(find.text('重试扫描'), findsOneWidget);
      await details(tester);
      expect(find.textContaining('permission denied'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'mag gate shows per-hand SDK counts, missing gate blocks START but not STOP',
    (tester) async {
      final transport = FakeTransport()
        ..initialControl = {
          'supported': true,
          'version': 1,
          'glove_init': sampleGloveInit(),
          'results': [],
        };
      final controller = await mountDashboard(tester, transport: transport);
      await connectBoard(tester, controller);
      expect(find.text('手套磁力计初始化'), findsOneWidget);
      expect(
        tester.widget<TrText>(keyed('glove_init_left')).data,
        contains('就绪通道 12 / 有效通道 16'),
      );
      expect(
        tester.widget<TrText>(keyed('glove_init_policy')).data,
        contains('SDK 阈值 ≥75%'),
      );
      expect(
        tester.widget<TrText>(keyed('glove_init_policy')).data,
        contains('不固定为 16'),
      );
      var record = controlStatus(2);
      (record['control'] as Map).remove('glove_init');
      transport.emitJson(record);
      await tester.pump();
      expect(find.text('板端未提供磁力计初始化状态'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNull,
      );
      record = controlStatus(3, recording: true);
      (record['control'] as Map).remove('glove_init');
      transport.emitJson(record);
      await tester.pump();
      expect(
        tester.widget<OutlinedButton>(keyed('record_stop_button')).onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets(
    'camera-only gate and blocked initialization visible without detailed mode',
    (tester) async {
      final transport = FakeTransport();
      final controller = await mountDashboard(tester, transport: transport);
      await connectBoard(tester, controller);
      final record = controlStatus(2);
      (record['control'] as Map)['glove_init'] = sampleGloveInit(
        scenario: 'missing',
      );
      transport.emitJson(record);
      await tester.pump();
      expect(find.text('未接入手套：允许仅相机录制'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNotNull,
      );
      final gate = sampleGloveInit()
        ..addAll({'can_record': false, 'reason': 'initializing'});
      (gate['left'] as Map<String, dynamic>).addAll({
        'state': 'initializing',
        'ready': false,
        'ready_count': 7,
        'fresh_count': 12,
      });
      record['seq'] = 3;
      (record['control'] as Map)['glove_init'] = gate;
      transport.emitJson(record);
      await tester.pump();
      expect(
        tester.widget<TrText>(keyed('glove_init_left')).data,
        contains('初始化中 · 就绪通道 7 / 有效通道 12'),
      );
      expect(
        tester.widget<FilledButton>(keyed('record_start_button')).onPressed,
        isNull,
      );
      expect(find.text('手套磁力计初始化中，请移动手套后等待就绪'), findsOneWidget);
      controller.commandResult = RecordingCommandResult(
        id: 'mag-rejected',
        action: 'start',
        ok: false,
        code: 'glove_not_ready',
        message: recordingResultExplanation('glove_not_ready'),
      );
      controller.setAutoReconnect(false);
      await tester.pump();
      expect(find.text('板端拒绝开始：手套磁力计未就绪，请初始化后等待最新状态'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  dashboardTestWidgets('采集页只显示两个录制类型并自动切换底层组合', (tester) async {
    final transport = FakeTransport()
      ..initialControl = {
        'supported': true,
        'version': 1,
        'profiles': true,
        'results': [],
      };
    final controller = await mountDashboard(tester, transport: transport);
    await connectBoard(tester, controller);
    final record = controlStatus(2);
    record['runtime_version'] = 1;
    record['selected_profile'] = 'gloves';
    record['recording_options'] = <Map<String, dynamic>>[
      {'id': 'gloves', 'title': '手套', 'ready': true, 'reason': ''},
      {'id': 'grippers', 'title': '夹爪1＋夹爪2', 'ready': true, 'reason': ''},
      {
        'id': 'grippers_ego',
        'title': '夹爪＋ego',
        'ready': true,
        'reason': '',
        'ego_source': 'ego/yctc',
      },
    ];
    transport.emitJson(record);
    await tester.pump();

    expect(keyed('record_mode_gloves'), findsOneWidget);
    expect(keyed('record_mode_grippers'), findsOneWidget);
    expect(find.text('手套磁力计初始化'), findsOneWidget);
    expect(find.text('夹爪1'), findsNothing);
    expect(find.text('grippers_ego'), findsNothing);

    await press(tester, keyed('record_mode_grippers'));
    expect(controller.selectedProfileCategory, 'grippers');
    // ego 已就绪时自动选择带 ego 的组合，不需要用户选择四种子组合。
    expect(controller.selectedProfile, 'grippers_ego');
    expect(find.text('手套磁力计初始化'), findsNothing);
    expect(find.text('夹爪1'), findsOneWidget);
    expect(find.text('夹爪2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  dashboardTestWidgets('ego 已就绪时不会误报当前没有可用 ego', (tester) async {
    final transport = FakeTransport()
      ..initialControl = {
        'supported': true,
        'version': 1,
        'profiles': true,
        'results': [],
      };
    final controller = await mountDashboard(tester, transport: transport);
    await connectBoard(tester, controller);
    final record = controlStatus(2);
    record['runtime_version'] = 1;
    record['state'] = 'READY';
    record['selected_profile'] = 'grippers';
    record['recording_options'] = <Map<String, dynamic>>[
      {'id': 'grippers', 'title': '夹爪1＋夹爪2', 'ready': true, 'reason': ''},
      {
        'id': 'grippers_ego',
        'title': '夹爪1＋夹爪2＋ego',
        'ready': true,
        'reason': '',
        'ego_source': 'ego/yctc',
      },
    ];
    transport.emitJson(record);
    await tester.pump();

    expect(controller.selectedProfile, 'grippers_ego');
    expect(find.textContaining('当前没有可用 ego'), findsNothing);
    expect(find.text('本次录制包含 ego · 专用 ego'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  dashboardTestWidgets('新版运行时始终显示左右手套初始化通道进度', (tester) async {
    final transport = FakeTransport()
      ..initialControl = {'supported': true, 'version': 1, 'results': []};
    final controller = await mountDashboard(tester, transport: transport);
    await connectBoard(tester, controller);
    final record = controlStatus(2);
    record['runtime_version'] = 1;
    record['selected_profile'] = 'gloves';
    record['devices'] = <String, dynamic>{
      ...Map<String, dynamic>.from(record['devices'] as Map),
      'gloves': <String, dynamic>{
        'connected': true,
        'ready': false,
        'state': 'initializing',
        'reason': '左手套初始化中',
        'components': <String, dynamic>{
          'left_hand': <String, dynamic>{
            'connected': true,
            'ready': false,
            'state': 'initializing',
            'ready_count': 7,
            'fresh_count': 12,
            'age_ms': 120,
          },
          'right_hand': <String, dynamic>{
            'connected': true,
            'ready': true,
            'state': 'ready',
            'ready_count': 16,
            'fresh_count': 16,
            'age_ms': 200,
          },
        },
      },
    };
    transport.emitJson(record);
    await tester.pump();

    await reveal(tester, keyed('runtime_glove_left'));
    expect(find.text('手套初始化'), findsOneWidget);
    expect(
      tester.widget<TrText>(keyed('runtime_glove_left')).data,
      contains('左手套 · 初始化中 · 就绪通道 7 / 有效通道 12'),
    );
    expect(
      tester.widget<TrText>(keyed('runtime_glove_right')).data,
      contains('右手套 · 初始化就绪 · 就绪通道 16 / 有效通道 16'),
    );
    expect(tester.takeException(), isNull);
  });

  dashboardTestWidgets('新版详细信息显示在线组件和新版SD字段而不是横线', (tester) async {
    final transport = FakeTransport()
      ..initialControl = {'supported': true, 'version': 1, 'results': []};
    final controller = await mountDashboard(tester, transport: transport);
    await connectBoard(tester, controller);
    final record = controlStatus(2);
    record['runtime_version'] = 1;
    record['selected_profile'] = 'grippers_ego';
    record['recording_options'] = <Map<String, dynamic>>[
      {
        'id': 'grippers_ego',
        'title': '夹爪＋ego',
        'ready': true,
        'reason': '',
        'ego_source': 'ego/yctc',
      },
    ];
    record['sd'] = <String, dynamic>{
      'mounted': true,
      'writable': true,
      'filesystem': 'exfat',
      'free_bytes': 20 * 1024 * 1024 * 1024,
      'recording_allowed': true,
    };
    record['devices'] = <String, dynamic>{
      'ego': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
        'reason': '',
      },
      'gripper1': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
        'reason': '',
      },
      'gripper2': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
        'reason': '',
      },
    };
    record['components'] = <String, dynamic>{
      'ego/yctc': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
        'error': '',
      },
      'gripper1/rgb': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
        'error': '',
      },
      'gripper1/yctc': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
        'error': '',
      },
      'gripper2/rgb': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
        'error': '',
      },
    };
    transport.emitJson(record);
    await tester.pump();
    await details(tester);

    await reveal(tester, find.text('SD 存储'));
    expect(find.text('可写'), findsOneWidget);
    expect(find.text('20.00 GB'), findsAtLeastNWidgets(1));
    await reveal(tester, find.text('ego信息'));
    expect(find.text('YCTC双目'), findsAtLeastNWidgets(1));
    await reveal(tester, find.text('夹爪1信息'));
    expect(find.text('RGB相机'), findsAtLeastNWidgets(1));
    expect(tester.takeException(), isNull);
  });

  dashboardTestWidgets('多组件状态使用短摘要和换行标签，不挤占窄屏', (tester) async {
    final transport = FakeTransport()
      ..initialControl = {'supported': true, 'version': 1, 'results': []};
    final controller = await mountDashboard(
      tester,
      size: const Size(320, 568),
      textScale: 2,
      transport: transport,
    );
    await connectBoard(tester, controller);
    final record = controlStatus(2);
    record['runtime_version'] = 1;
    record['state'] = 'INITIALIZING';
    record['selected_profile'] = 'grippers';
    record['recording_options'] = <Map<String, dynamic>>[
      {
        'id': 'grippers',
        'title': '夹爪1',
        'roles': <String>['gripper1'],
        'ready': false,
        'reason': '2个组件未连接',
      },
    ];
    record['sd'] = <String, dynamic>{
      'mounted': true,
      'writable': true,
      'free_bytes': 10 * 1024 * 1024 * 1024,
      'recording_allowed': true,
    };
    record['devices'] = <String, dynamic>{
      'ego': <String, dynamic>{'connected': false},
      'gripper1': <String, dynamic>{
        'connected': true,
        'ready': false,
        'state': 'incomplete',
        'reason': '2个组件未连接',
      },
      'gripper2': <String, dynamic>{'connected': false},
      'gloves': <String, dynamic>{
        'connected': false,
        'ready': false,
        'reason': 'no_gloves',
        'components': <String, dynamic>{},
      },
    };
    record['components'] = <String, dynamic>{
      'gripper1/rgb': <String, dynamic>{
        'connected': false,
        'ready': false,
        'state': 'missing',
      },
      'gripper1/grip': <String, dynamic>{
        'connected': false,
        'ready': false,
        'state': 'missing',
      },
      'gripper1/tactile_left': <String, dynamic>{
        'connected': true,
        'ready': false,
        'state': 'fault',
        'error': '触觉Flash身份校验失败：USB连接代和侧别信息与当前设备不一致，请重新插拔后重试',
      },
      'gripper1/tactile_right': <String, dynamic>{
        'connected': true,
        'ready': false,
        'state': 'initializing',
      },
      'gripper1/yctc': <String, dynamic>{
        'connected': true,
        'ready': true,
        'state': 'ready',
      },
    };
    transport.emitJson(record);
    await tester.pump();

    await reveal(tester, keyed('gripper1_status_card'));
    expect(find.text('2个组件未连接'), findsAtLeastNWidgets(1));
    expect(find.text('RGB相机 · 未连接'), findsOneWidget);
    expect(find.text('左触觉相机 · 故障'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await details(tester);
    await reveal(tester, find.text('夹爪1信息'));
    expect(find.text('左触觉相机错误'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  const layouts = <String, (Size, double)>{
    'small phone': (Size(320, 568), 1),
    'large accessibility text': (Size(320, 568), 2),
    'small landscape': (Size(568, 320), 2),
    'tablet': (Size(1024, 768), 1),
  };
  for (final layout in layouts.entries) {
    dashboardTestWidgets(
      'all pages and long details scroll without overflow: ${layout.key}',
      (tester) async {
        final transport = FakeTransport()
          ..initialControl = {
            'supported': true,
            'version': 1,
            'glove_init': sampleGloveInit(),
            'results': [],
          };
        final controller = await mountDashboard(
          tester,
          size: layout.value.$1,
          textScale: layout.value.$2,
          transport: transport,
        );
        expect(find.text('尚未收到状态'), findsOneWidget);
        await connectBoard(tester, controller);
        var seq = 1;
        for (final scenario in [
          'normal',
          'missing',
          'recording',
          'unassigned',
        ]) {
          final record = sampleStatus(++seq, scenario: scenario);
          record['control'] = {
            'supported': true,
            'version': 1,
            'glove_init': sampleGloveInit(scenario: scenario),
            'results': [],
            'path': '/mnt/sdcard/${'long_directory_' * 20}',
            'last_error': '技术错误_' * 40,
          };
          transport.emitJson(record);
          await tester.pump();
          expect(tester.takeException(), isNull, reason: '$scenario basic');
          if (scenario == 'missing') {
            await reveal(tester, find.text('等待板端识别设备。'));
            expect(find.text('右手套'), findsNothing);
            expect(find.text('未挂载'), findsOneWidget);
            expect(find.text('93.60 GB'), findsNothing);
          } else if (scenario == 'recording') {
            expect(find.text('右手套'), findsNothing);
            expect(find.text('录制类型'), findsNothing);
            await reveal(tester, keyed('record_stop_button'));
            expect(find.text('93.60 GB'), findsOneWidget);
          } else {
            await reveal(tester, find.text('右手套'));
            expect(find.text('93.60 GB'), findsOneWidget);
          }
          await details(tester);
          await reveal(tester, find.text('开发板'));
          expect(tester.takeException(), isNull, reason: '$scenario details');
          if (scenario == 'unassigned') {
            expect(find.textContaining('STOUCH-U-003'), findsOneWidget);
          }
          await details(tester, enabled: false);
        }
        // The final unresolved demo scenario correctly blocks START; use a
        // fresh, genuinely ready gate for the pending-command layout exercise.
        transport.emitJson(controlStatus(++seq));
        await tester.pump();
        await press(tester, keyed('record_start_button'));
        expect(controller.commandPending, isTrue);
        await details(tester);
        await reveal(tester, find.text(controller.pendingCommand!.id));
        expect(tester.takeException(), isNull);
        await controller.disconnect();
        controller.commandResult = RecordingCommandResult(
          id: 'opaque-command-identifier-' * 20,
          action: 'start',
          ok: false,
          code: 'timeout',
          message: '等待确认超时，执行结果未知；技术错误_' * 30,
        );
        controller.setAutoReconnect(false);
        await tester.pump();
        await reveal(tester, find.text('指令结果'));
        expect(tester.takeException(), isNull, reason: 'long result and ID');
        await press(tester, keyed('nav_logs'));
        await reveal(tester, keyed('export_button'));
        expect(tester.takeException(), isNull);
        await press(tester, keyed('nav_devices'));
        await reveal(tester, keyed('scan_button'));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
