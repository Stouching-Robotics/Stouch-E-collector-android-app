import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:rv1126_monitor/app_localizations.dart';
// 验证两级菜单的实际请求目标，防止选择夹爪2却取到夹爪1；不模拟真实蓝牙延迟。
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/auxiliary/board_tools_controller.dart';
import 'package:rv1126_monitor/preview/preview_view.dart';

class PreviewSpy extends BoardToolsController {
  PreviewSpy() : super(null) {
    allowed = true;
    supported = true;
  }
  final requests = <String>[];
  @override
  Future<void> capturePreview(String target) async {
    requests.add(target);
    previewImageTarget = target;
    // 控件测试用的有效1像素PNG，只用于Image.memory布局；不经过正式JPEG协议。
    preview = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
    );
    notifyListeners();
  }
}

Map<String, dynamic> status({int version = 2, String? missing}) => {
  'preview_version': version,
  'components': {
    for (final group in ['gripper1', 'gripper2', 'ego'])
      for (final camera in ['rgb', 'tactile_left', 'tactile_right', 'yctc'])
        '$group/$camera': {
          'connected': missing != '$group/$camera',
          'ready': missing != '$group/$camera',
        },
  },
};
Future<void> mount(
  WidgetTester t,
  PreviewSpy tools,
  Map<String, dynamic> state,
) async {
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
          child: PreviewPanel(tools: tools, status: state),
        ),
      ),
    ),
  );
}

Finder key(String value) => find.byKey(ValueKey(value));
void main() {
  testWidgets('选择不发请求；两级选择后点击才获取对应RGB最新图，每次点击都请求', (t) async {
    final tools = PreviewSpy();
    addTearDown(tools.dispose);
    await mount(t, tools, status());
    await t.tap(key('preview_group_gripper2'));
    await t.pump();
    expect(tools.requests, isEmpty);
    await t.tap(key('capture_preview'));
    await t.pump();
    await t.tap(key('capture_preview'));
    await t.pump();
    expect(tools.requests, ['gripper2.rgb', 'gripper2.rgb']);
    expect(find.text('上次取图：夹爪2 RGB'), findsOneWidget);
  });
  testWidgets('切换到另一相机后不显示上一相机图片；触觉和双目目标正确', (t) async {
    final tools = PreviewSpy();
    addTearDown(tools.dispose);
    await mount(t, tools, status());
    await t.tap(key('capture_preview'));
    await t.pump();
    await t.tap(key('preview_camera_tactile_left'));
    await t.pump();
    expect(find.byType(Image), findsNothing);
    expect(tools.requests, ['gripper1.rgb']);
    await t.tap(key('capture_preview'));
    await t.pump();
    await t.tap(key('preview_camera_yctc'));
    await t.pump();
    await t.tap(key('capture_preview'));
    await t.pump();
    expect(tools.requests, [
      'gripper1.rgb',
      'gripper1.tactile_left',
      'gripper1.yctc',
    ]);
  });
  testWidgets('ego只有双目；不携带上一个夹爪RGB选择', (t) async {
    final tools = PreviewSpy();
    addTearDown(tools.dispose);
    await mount(t, tools, status());
    await t.tap(key('preview_group_ego'));
    await t.pump();
    expect(key('preview_camera_rgb'), findsNothing);
    expect(key('preview_camera_tactile_left'), findsNothing);
    expect(key('preview_camera_yctc'), findsOneWidget);
    await t.tap(key('capture_preview'));
    await t.pump();
    expect(tools.requests, ['ego.yctc']);
  });
  testWidgets('缺失组件显示未连接且禁止取图，其他已就绪组件仍可预览', (t) async {
    final tools = PreviewSpy();
    addTearDown(tools.dispose);
    await mount(t, tools, status(missing: 'gripper1/tactile_left'));
    await t.tap(key('preview_camera_tactile_left'));
    await t.pump();
    expect(find.text('该相机未连接'), findsOneWidget);
    expect(t.widget<FilledButton>(key('capture_preview')).onPressed, isNull);
    await t.tap(key('preview_camera_rgb'));
    await t.pump();
    expect(t.widget<FilledButton>(key('capture_preview')).onPressed, isNotNull);
    tools.allowed = false;
    tools.notifyListeners();
    await t.pump();
    expect(t.widget<FilledButton>(key('capture_preview')).onPressed, isNull);
  });
  testWidgets('旧板端禁用双目但保留RGB和触觉', (t) async {
    final tools = PreviewSpy();
    addTearDown(tools.dispose);
    await mount(t, tools, status(version: 1));
    await t.tap(key('preview_camera_yctc'));
    await t.pump();
    expect(t.widget<FilledButton>(key('capture_preview')).onPressed, isNull);
    expect(find.textContaining('尚未接入双目预览'), findsOneWidget);
    await t.tap(key('preview_camera_rgb'));
    await t.pump();
    expect(t.widget<FilledButton>(key('capture_preview')).onPressed, isNotNull);
  });
}
