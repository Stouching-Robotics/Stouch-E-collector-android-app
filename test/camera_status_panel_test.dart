import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:rv1126_monitor/app_localizations.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/camera_status_panel.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'dashboard_test.dart' as dashboard;
import 'wrist_dashboard_test.dart' show wristStatus, WristTransport;

Map<String, dynamic> cameraFixture({String state = 'IDLE'}) {
  final result = wristStatus(20)..['state'] = state;
  final components = Map<String, dynamic>.from(result['components'] as Map);
  result['components'] = components;
  for (final i in [1, 2]) {
    components['hand_rgb$i/rgb'] = <String, dynamic>{
      'connected': true,
      'ready': true,
      'selected': true,
      'state': state == 'RECORDING' ? 'streaming' : 'ready',
      'exposure_mode': 1,
      'exposure_us': 5000,
      'sync_mode': 'external_trigger',
      if (state == 'RECORDING') 'received_frames': 3600,
      if (state == 'RECORDING') 'last_frame_age_ms': 12,
    };
  }
  return result;
}

Future<void> panel(
  WidgetTester t,
  Map<String, dynamic> data, {
  bool fresh = true,
  double width = 360,
  double scale = 1,
  String? font,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 1100);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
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
      theme: ThemeData(fontFamily: font),
      home: Scaffold(
        body: SingleChildScrollView(
          child: RepaintBoundary(
            key: const ValueKey('camera_status_capture'),
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(16),
              child: CameraStatusPanel(
                status: BoardStatus.fromJson(data),
                fresh: fresh,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pump();
}

void main() {
  testWidgets('客户界面仅显示五个设备的基本状态', (t) async {
    await panel(t, cameraFixture());
    expect(find.text('腕部相机1 · 就绪'), findsOneWidget);
    expect(find.text('腕部相机2 · 就绪'), findsOneWidget);
    expect(find.textContaining('最近回读'), findsNothing);
    expect(find.textContaining('ms'), findsNothing);
    expect(find.textContaining('帧'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('断开一路时不沿用曝光或就绪状态', (t) async {
    final data = cameraFixture();
    (data['components'] as Map)['hand_rgb2/rgb'] = {
      'connected': false,
      'ready': false,
      'state': 'missing',
    };
    await panel(t, data);
    expect(find.text('腕部相机1 · 就绪'), findsOneWidget);
    expect(find.text('腕部相机2 · 未连接'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('数据超时与有数据取流分别显示', (t) async {
    final data = cameraFixture(state: 'RECORDING');
    (data['components'] as Map)['hand_rgb2/rgb']['state'] = 'data_stale';
    await panel(t, data);
    expect(find.text('腕部相机1 · 录制中'), findsOneWidget);
    expect(find.text('腕部相机2 · 异常'), findsOneWidget);
    expect(find.textContaining('3600'), findsNothing);
  });

  testWidgets('过期状态不再显示正在取流', (t) async {
    await panel(t, cameraFixture(state: 'RECORDING'), fresh: false);
    expect(find.text('正在取流'), findsNothing);
    expect(find.textContaining('已接收'), findsNothing);
    expect(find.text('腕部相机1 · 待更新'), findsOneWidget);
    expect(find.text('腕部相机2 · 待更新'), findsOneWidget);
  });

  testWidgets('自动曝光不把快门残值显示为实际曝光', (t) async {
    final data = cameraFixture();
    (data['components'] as Map)['hand_rgb1/rgb']['exposure_mode'] = 3;
    (data['components'] as Map)['hand_rgb1/rgb']['exposure_us'] = 1000;
    await panel(t, data);
    expect(find.textContaining('曝光'), findsNothing);
    expect(find.textContaining('1000'), findsNothing);
  });

  testWidgets('窄屏大字体和错误信息不溢出', (t) async {
    final data = cameraFixture();
    (data['components'] as Map)['hand_rgb2/rgb'].addAll({
      'state': 'fault',
      'error': 'USB 连接断开，请检查相机数据线及供电',
    });
    await panel(t, data, width: 320, scale: 2);
    expect(find.text('腕部相机2 · 异常'), findsOneWidget);
    expect(find.textContaining('USB'), findsNothing);
    expect(t.takeException(), isNull);
  });

  dashboard.dashboardTestWidgets('录制时保留设备状态并收起初始化进度', (t) async {
    final wire = WristTransport();
    final c = await dashboard.mountDashboard(
      t,
      transport: wire,
      size: const Size(430, 1200),
    );
    await dashboard.connectBoard(t, c);
    wire.emitJson(cameraFixture(state: 'RECORDING'));
    await t.pump();
    await t.pump();
    expect(dashboard.keyed('camera_status_panel'), findsOneWidget);
    expect(find.text('腕部相机1 · 录制中'), findsOneWidget);
    expect(find.text('手套磁力计初始化'), findsNothing);
    expect(dashboard.keyed('record_stop_button'), findsOneWidget);
  });

  testWidgets('设备状态实际渲染预览', (t) async {
    const output = String.fromEnvironment('STATUS_SCREENSHOT');
    const fontFile = String.fromEnvironment('STATUS_FONT');
    String? family;
    if (output.isNotEmpty && fontFile.isNotEmpty) {
      await t.runAsync(() async {
        final data = await File(fontFile).readAsBytes();
        final loader = FontLoader('StatusPreview');
        loader.addFont(Future.value(ByteData.sublistView(data)));
        await loader.load();
      });
      family = 'StatusPreview';
    }
    await panel(t, cameraFixture(), width: 430, font: family);
    if (output.isNotEmpty) {
      final boundary = t.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('camera_status_capture')),
      );
      await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(output);
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    expect(t.takeException(), isNull);
  });
}
