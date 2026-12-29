import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/app_localizations.dart';
import 'package:rv1126_monitor/app_preferences.dart';

import 'dashboard_test.dart' as ui;
import 'fake_transport.dart';
import 'wrist_dashboard_test.dart' show WristTransport, wristStatus;

void main() {
  test(
    'English presentation covers dynamic device labels and preserves paths',
    () {
      const en = AppStrings(Locale('en'));
      const zh = AppStrings(Locale('zh'));
      expect(en.text('腕部相机1 · 就绪'), 'Wrist camera 1 · Ready');
      expect(en.text('当前组合：ego＋手套＋腕部'), 'Selected mode: Ego + gloves + wrists');
      expect(en.text('1/2 已接入 · 0/2 就绪'), '1/2 connected · 0/2 ready');
      expect(en.text('板端取图时帧龄：25 毫秒'), 'Frame age on board: 25 ms');
      expect(en.text('/mnt/sdcard/手套/024'), '/mnt/sdcard/手套/024');
      expect(zh.text('腕部相机1 · 就绪'), '腕部相机1 · 就绪');
      expect(en.text('硬件同步'), 'Hardware sync');
      expect(
        en.text('时长：00:01:23 · 大小：大小未知 · 完整结束'),
        'Duration: 00:01:23 · Size: Unknown · Complete',
      );
      expect(
        en.text('当前设备组合不支持同时录制。选用不同类型的模块时，仅支持 Ego 双目＋手套＋腕部相机。'),
        'Unsupported recording combination. Mixed module types require Ego stereo, gloves, and wrist cameras.',
      );
      expect(
        en.text('同步设置\nSD 卡剩余空间不足（10 MiB，至少需要 512 MiB）'),
        'Sync settings\nInsufficient SD space (10 MiB free, 512 MiB required)',
      );
      expect(zh.text('同步设置\n大小未知'), '同步设置\n大小未知');
    },
  );

  ui.dashboardTestWidgets('APK default overrides the phone locale', (t) async {
    const chineseDefault =
        String.fromEnvironment('APP_DEFAULT_LANGUAGE', defaultValue: 'en') ==
        'zh';
    t.platformDispatcher.localeTestValue = const Locale(
      chineseDefault ? 'en' : 'zh',
    );
    addTearDown(t.platformDispatcher.clearLocaleTestValue);
    final prefs = AppPreferences(persist: false);
    await ui.mountDashboard(t, prefs: prefs, size: const Size(390, 844));
    expect(find.text(chineseDefault ? '采集' : 'Capture'), findsWidgets);
    expect(find.text(chineseDefault ? '设备' : 'Devices'), findsOneWidget);
    expect(
      find.text(chineseDefault ? '开始录制' : 'Start recording'),
      findsOneWidget,
    );
    expect(
      find.text(chineseDefault ? 'Start recording' : '开始录制'),
      findsNothing,
    );
    await ui.press(t, ui.keyed('settings_button'));
    expect(find.text(chineseDefault ? '设置' : 'Settings'), findsOneWidget);
    expect(find.text(chineseDefault ? '语言' : 'Language'), findsOneWidget);
    expect(find.text(chineseDefault ? '中文' : 'English'), findsOneWidget);
    expect(
      t.widget<MaterialApp>(find.byType(MaterialApp)).title,
      'stouch-conllect',
    );
    expect(t.takeException(), isNull);
  });

  ui.dashboardTestWidgets(
    'English wrist status and all main tabs fit a narrow screen',
    (t) async {
      final prefs = AppPreferences(
        persist: false,
        language: AppLanguage.english,
      );
      final wire = WristTransport();
      final c = await ui.mountDashboard(
        t,
        prefs: prefs,
        transport: wire,
        size: const Size(320, 720),
        textScale: 1.3,
      );
      await ui.connectBoard(t, c);
      wire.emitJson(wristStatus(2));
      await t.pump();
      expect(find.text('Wrist camera 1 · Ready'), findsOneWidget);
      for (final page in [
        'nav_status',
        'nav_devices',
        'nav_data',
        'nav_logs',
      ]) {
        await ui.press(t, ui.keyed(page));
        final untranslated = t
            .widgetList<Text>(find.byType(Text))
            .map((v) => v.data ?? '')
            .where((s) => RegExp(r'[\u4e00-\u9fff]').hasMatch(s))
            .toList();
        untranslated.addAll(
          t
              .widgetList<SelectableText>(find.byType(SelectableText))
              .map((v) => v.data ?? '')
              .where((s) => RegExp(r'[\u4e00-\u9fff]').hasMatch(s)),
        );
        expect(
          untranslated,
          isEmpty,
          reason: 'Untranslated customer labels on $page',
        );
        expect(t.takeException(), isNull);
      }
    },
  );

  ui.dashboardTestWidgets(
    'switching language retains the connection and sends no commands',
    (t) async {
      final prefs = AppPreferences(
        persist: false,
        language: AppLanguage.english,
      );
      final wire = FakeTransport();
      final c = await ui.mountDashboard(
        t,
        prefs: prefs,
        transport: wire,
        size: const Size(390, 844),
      );
      await ui.connectBoard(t, c);
      final received = c.status?.seq;
      await ui.press(t, ui.keyed('settings_button'));
      await t.tap(ui.keyed('language_selector'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.tap(find.text('Chinese').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      expect(prefs.language, AppLanguage.chinese);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('语言'), findsOneWidget);
      expect(find.text('中文'), findsOneWidget);
      expect(c.connected, isTrue);
      expect(c.status?.seq, received);
      expect(c.commandPending, isFalse);
      expect(wire.writes, isEmpty);
      await t.tap(ui.keyed('language_selector'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.tap(find.text('英语').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('未连接'), findsNothing);
      expect(prefs.language, AppLanguage.english);
      expect(c.connected, isTrue);
      expect(t.takeException(), isNull);
    },
  );
}
