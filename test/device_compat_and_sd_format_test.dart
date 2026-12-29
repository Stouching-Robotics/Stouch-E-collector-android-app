import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/app_preferences.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/protocol.dart';

import 'fake_transport.dart';

Map<String, dynamic> _boardPayload({
  required Map<String, dynamic> sd,
  required List<Map<String, dynamic>> selectableDevices,
}) => <String, dynamic>{
  'device': 'stouch-conllect-test',
  'seq': 1,
  'ts': '2026-12-02T05:00:00Z',
  'state': 'IDLE',
  'service_version': 'v0.3.3',
  'sdk_version': 'v0.3.1',
  'sd': sd,
  'camera': {
    'connected': true,
    'serial': 'ZXCZ-1',
    'firmware': 'V7',
    'supported_versions': 'V8（兼容 V7）',
  },
  'gloves': {'left': {'connected': false}, 'right': {'connected': false}},
  'recordings': {'count': 0, 'latest': null},
  'bluetooth': {'name': 'stouch-conllect-test', 'adapter': 'hci0'},
  'selectable_devices': selectableDevices,
  'selectable_catalog_rev': 2,
  'control': {
    'supported': true,
    'version': 1,
    'custom_selection': true,
    'state': 'IDLE',
    'recording_options': [
      {'id': 'ego', 'title': '单 ego', 'ready': true, 'reason': ''},
    ],
  },
};

void main() {
  test('BoardStatus detects FAT32 and exposes versions', () {
    final fat = BoardStatus.fromJson(
      _boardPayload(
        sd: {
          'mounted': true,
          'fstype': 'vfat',
          'filesystem': 'FAT32',
          'recording_allowed': false,
          'block_code': 'sd_fat32_unsupported',
          'block_reason': '当前 SD 卡为 FAT32 格式，禁止录制（单文件上限 4 GB，连续录制约 30 分钟会失败），请备份数据后格式化为 exFAT',
          'free_gb': 80.0,
        },
        selectableDevices: const [],
      ),
    );
    expect(fat.sdIsFat32, isTrue);
    expect(fat.sdRecordingBlocked, isTrue);
    expect(fat.sdBlockReason, contains('exFAT'));
    expect(fat.serviceVersion, 'v0.3.3');
    expect(fat.sdkVersion, 'v0.3.1');
    expect(fat.boardVersionSummary, 'v0.3.3 (SDK v0.3.1)');

    final exfat = BoardStatus.fromJson(
      _boardPayload(
        sd: {
          'mounted': true,
          'fstype': 'exfat',
          'filesystem': 'exFAT',
          'recording_allowed': true,
          'free_gb': 117.0,
        },
        selectableDevices: const [],
      ),
    );
    expect(exfat.sdIsFat32, isFalse);
    expect(exfat.sdRecordingBlocked, isFalse);
  });

  test('validateCustomSelection blocks unsupported firmware and reports legacy warnings', () {
    final egoV7 = SelectableDevice.fromJson({
      'i': 0,
      'id': 'yctc:1',
      't': 'ego_yctc',
      'l': 'Ego 双目',
      'fw': 'V7',
      'cs': 'legacy',
      'cr': 'Ego 为 V7 旧版固件（兼容），建议升级至 V8',
      'sv': 'V8（兼容 V7）',
      'r': true,
    })!;
    final badGlove = SelectableDevice.fromJson({
      'i': 1,
      'id': 'glove:R',
      't': 'glove',
      'l': '右手套',
      'fw': '1.4.12',
      'cs': 'unsupported',
      'cr': '手套固件 v1.4.1（1.4.12）存在压力矩阵映射缺陷，禁止录制，请升级至 v1.4.2+',
      'sv': '≥1.2.20 / v1.4.2+ / 2.0.6（兼容 1.2.13~1.2.19）',
      'r': false,
    })!;

    // Selecting only Ego V7: allowed, with legacy upgrade reminder
    final okLegacy = validateCustomSelection(
      devices: [egoV7, badGlove],
      selectedIds: {'yctc:1'},
      syncMode: CustomSyncMode.hardware,
    );
    expect(okLegacy.valid, isTrue);
    expect(okLegacy.legacyWarnings, hasLength(1));
    expect(okLegacy.legacyWarnings.first, contains('建议升级'));

    // Selecting unsupported glove v1.4.1: blocked with exact reason
    final blocked = validateCustomSelection(
      devices: [egoV7, badGlove],
      selectedIds: {'yctc:1', 'glove:R'},
      syncMode: CustomSyncMode.hardware,
    );
    expect(blocked.valid, isFalse);
    expect(blocked.error, contains('v1.4.1'));
    expect(blocked.error, contains('禁止录制'));
  });

  testWidgets('Dashboard blocks FAT32 SD card, shows App/Box versions and device firmware badges', (
    tester,
  ) async {
    final transport = FakeTransport()..sendOnConnect = false;
    final ctrl = MonitorController(transport: transport);
    final prefs = AppPreferences();
    const appVersion = 'v1.11.5';

    await tester.pumpWidget(
      MonitorApp(controller: ctrl, prefs: prefs, appVersion: appVersion),
    );

    const dev = NearbyDevice(
      id: 'AA:BB:CC:DD:EE:11',
      name: 'stouch-conllect-test',
      rssi: -50,
      target: true,
    );
    final conn = ctrl.connect(dev);
    await tester.pump();
    transport.emitJson(
      _boardPayload(
        sd: {
          'mounted': true,
          'fstype': 'vfat',
          'filesystem': 'FAT32',
          'recording_allowed': false,
          'block_code': 'sd_fat32_unsupported',
          'block_reason': '当前 SD 卡为 FAT32 格式，禁止录制（单文件上限 4 GB，连续录制约 30 分钟会失败），请备份数据后格式化为 exFAT',
          'free_gb': 80.0,
        },
        selectableDevices: [
          {
            'i': 0,
            'id': 'yctc:1',
            't': 'ego_yctc',
            'l': 'Ego 双目',
            'fw': 'V7',
            'cs': 'legacy',
            'cr': 'Ego 为 V7 旧版固件（兼容），建议升级至 V8',
            'sv': 'V8（兼容 V7）',
            'r': true,
          },
          {
            'i': 1,
            'id': 'glove:L',
            't': 'glove',
            'l': '左手套',
            'fw': '1.2.201',
            'cs': 'ok',
            'sv': '≥1.2.20 / v1.4.2+ / 2.0.6（兼容 1.2.13~1.2.19）',
            'r': true,
          },
        ],
      ),
    );
    await conn;
    await tester.pumpAndSettle();

    expect(ctrl.canStartRecording, isFalse);
    expect(find.byKey(const ValueKey('sd_format_block_notice')), findsOneWidget);
    expect(find.textContaining('exFAT'), findsWidgets);
    expect(find.byKey(const ValueKey('version_summary_strip')), findsOneWidget);
    expect(find.textContaining(appVersion), findsWidgets);
    expect(find.textContaining('v0.3.3'), findsWidgets);
    expect(find.byKey(const ValueKey('device_fw_yctc:1')), findsOneWidget);
    expect(find.byKey(const ValueKey('device_fw_glove:L')), findsOneWidget);

    // Open Settings bottom sheet and verify App & Box versions are displayed
    await tester.tap(find.byKey(const ValueKey('settings_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings_app_version')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_board_version')), findsOneWidget);
    expect(find.text(appVersion), findsOneWidget);
    expect(find.text('v0.3.3 (SDK v0.3.1)'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    ctrl.dispose();
    prefs.dispose();
  });
}
