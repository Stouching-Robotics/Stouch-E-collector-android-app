// Opt-in layout previews, not evidence of a physical BLE or recording test.
// flutter test test/ui_preview_test.dart --dart-define=UI_PREVIEW=true
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/app_preferences.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/glove_init.dart';

import 'fake_transport.dart';

void main() {
  testWidgets('capture compact white interface and settings with sample data', (
    tester,
  ) async {
    if (!const bool.fromEnvironment('UI_PREVIEW')) return;
    await tester.runAsync(() async {
      final linuxFont = File(
        '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
      );
      final font = await linuxFont.exists()
          ? linuxFont
          : File('C:/Windows/Fonts/msyh.ttc');
      if (await font.exists()) {
        final loader = FontLoader('Roboto')
          ..addFont(
            Future.value(ByteData.sublistView(await font.readAsBytes())),
          );
        await loader.load();
      }
      final flutterRoot = Platform.environment['FLUTTER_ROOT'];
      final icons = flutterRoot == null
          ? null
          : File(
              '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
            );
      if (icons != null && await icons.exists()) {
        await (FontLoader('MaterialIcons')..addFont(
              Future.value(ByteData.sublistView(await icons.readAsBytes())),
            ))
            .load();
      }
    });
    debugPrint('PREVIEW fonts loaded');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    final transport = FakeTransport()
      ..initialControl = {
        'supported': true,
        'version': 1,
        'glove_init': sampleGloveInit(),
        'current_take': 314,
        'path': '/mnt/sdcard/rv_collect/314',
        'last_error': '',
        'results': [],
      };
    final controller = MonitorController(transport: transport);
    const language = String.fromEnvironment(
      'UI_PREVIEW_LANGUAGE',
      defaultValue: 'zh',
    );
    final prefs = AppPreferences(
      persist: false,
      language: language == 'en' ? AppLanguage.english : AppLanguage.chinese,
    );
    final boundaryKey = GlobalKey();
    Future<void> capture(String name) async {
      await tester.pump(const Duration(milliseconds: 300));
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        const output = String.fromEnvironment(
          'UI_PREVIEW_OUTPUT',
          defaultValue: '../deliverables/ui-v1.3',
        );
        final file = File('$output/$name.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    try {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: MonitorApp(controller: controller, prefs: prefs),
        ),
      );
      debugPrint('PREVIEW app mounted');
      await controller.connect(
        const NearbyDevice(
          id: '60:48:9C:42:32:C5',
          name: 'rv1126_test',
          rssi: -55,
          target: true,
        ),
      );
      debugPrint('PREVIEW sample connected');
      await tester.pump();
      await capture('collection');
      await tester.tap(find.byKey(const ValueKey('settings_button')));
      await tester.pump(const Duration(milliseconds: 400));
      await capture('settings');
      await tester.tap(find.byKey(const ValueKey('details_switch')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('settings_close_button')));
      await tester.pump(const Duration(milliseconds: 400));
      await capture('details');
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      var finished = false;
      controller.shutdown().then((_) => finished = true);
      for (var i = 0; i < 30 && !finished; i++) {
        await tester.pump(const Duration(milliseconds: 1));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(finished, isTrue);
      controller.dispose();
      prefs.dispose();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }
  });
}
