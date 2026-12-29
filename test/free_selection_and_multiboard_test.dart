import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/app_localizations.dart';
import 'package:rv1126_monitor/app_preferences.dart';
import 'package:rv1126_monitor/auxiliary/auxiliary_client.dart';
import 'package:rv1126_monitor/auxiliary/board_tools_controller.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/dashboard.dart';
import 'package:rv1126_monitor/multi_board_manager.dart';
import 'package:rv1126_monitor/preview/preview_view.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/recording/recording_control.dart';
import 'package:rv1126_monitor/recordings/recordings_client.dart';

import 'fake_transport.dart';

class _AuxFakeTransport extends FakeTransport implements AuxiliaryBleTransport {
  @override
  int get safeMtu => 185;

  @override
  Future<void> writeAuxiliary(List<int> value) async {}

  @override
  Future<List<int>> readAuxiliary() async => const [];
}

class _OrderedAuxFakeTransport extends _AuxFakeTransport {
  final List<String> callOrder = [];
  final List<int> _reqBuf = [];
  Uint8List _replyBytes = Uint8List(0);
  Uint8List _activeId = Uint8List(8);
  int _readOffset = 0;
  int _valueSize = 182;

  @override
  Future<void> writeControl(List<int> value) async {
    callOrder.add('control:${value.length > 1 ? value[1] : -1}');
    await super.writeControl(value);
  }

  @override
  Future<void> writeAuxiliary(List<int> value) async {
    final packet = Uint8List.fromList(value);
    if (packet.length < 16) return;
    final op = packet[1];
    final header = ByteData.sublistView(packet);
    final offset = header.getUint32(10, Endian.little);
    final valSize = header.getUint16(14, Endian.little);
    _activeId = Uint8List.fromList(packet.sublist(2, 10));
    _valueSize = valSize;
    if (op == 1) {
      if (offset == 0) {
        _reqBuf.clear();
        callOrder.add('aux:start');
      }
      _reqBuf.addAll(packet.sublist(16));
    } else if (op == 4) {
      callOrder.add('aux:commit');
      final req = jsonDecode(utf8.decode(_reqBuf)) as Map<String, dynamic>;
      final target = req['target']?.toString() ?? 'ego.yctc';
      final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0xff, 0xd9]);
      final reply = {
        'ok': true,
        'data': {
          'target': target,
          'jpeg_base64': base64Encode(jpeg),
          'sha256': sha256.convert(jpeg).toString(),
          'source_age_ms': 4,
        },
      };
      _replyBytes = Uint8List.fromList(utf8.encode(jsonEncode(reply)));
    } else if (op == 3) {
      _readOffset = offset;
    }
  }

  @override
  Future<List<int>> readAuxiliary() async {
    final maxChunk = _valueSize - 18;
    final end = min(_readOffset + maxChunk, _replyBytes.length);
    final piece = _replyBytes.sublist(_readOffset, end);
    final out = Uint8List(18 + piece.length);
    out[0] = 1;
    out[1] = 0x11;
    out.setRange(2, 10, _activeId);
    ByteData.sublistView(out)
      ..setUint32(10, _readOffset, Endian.little)
      ..setUint32(14, _replyBytes.length, Endian.little);
    out.setRange(18, out.length, piece);
    return out;
  }
}

Map<String, dynamic> _customBoardStatus({
  required String deviceName,
  required int seq,
  String state = 'IDLE',
  int catalogRev = 3,
  List<Map<String, dynamic>>? selectableDevices,
  Map<String, dynamic>? customSelection,
}) {
  final devices =
      selectableDevices ??
      [
        {
          'i': 0,
          'id': 'ego:1',
          't': 'ego_yctc',
          'l': 'Ego 双目',
          's': '',
          'sn': 'ZXCZ-001',
          'r': true,
          'pg': 'ego',
        },
        {
          'i': 1,
          'id': 'finger:L',
          't': 'fingertip',
          'l': '左指套',
          's': 'left',
          'sn': 'FL01',
          'r': true,
          'pg': '',
        },
        {
          'i': 2,
          'id': 'finger:R',
          't': 'fingertip',
          'l': '右指套',
          's': 'right',
          'sn': 'FR01',
          'r': true,
          'pg': '',
        },
        {
          'i': 3,
          'id': 'decxin:1',
          't': 'decxin',
          'l': '腕部相机 1',
          's': '',
          'sn': 'W1',
          'r': true,
          'pg': 'hand_rgb1',
        },
      ];
  return {
    'device': deviceName,
    'seq': seq,
    'ts': '2026-11-30T10:00:00Z',
    'state': state,
    'sd': {'mounted': true, 'free_gb': 48.5, 'writable': true},
    'camera': {'connected': true, 'serial': 'ZXCZ-001'},
    'gloves': {
      'connected': 2,
      'left': {'connected': true, 'serial': 'FL01', 'side': 'left'},
      'right': {'connected': true, 'serial': 'FR01', 'side': 'right'},
    },
    'extensions_version': 1,
    'preview_version': 2,
    'preview_targets': ['ego.yctc', 'hand_rgb1.rgb'],
    'selectable_devices': devices,
    'selectable_catalog_rev': catalogRev,
    'custom_selection': customSelection,
    'control': {
      'supported': true,
      'version': 1,
      'profiles': true,
      'custom_selection': true,
      'control_v3': true,
      'legacy_preview': true,
      'state': state,
      'current_take': 8,
      'path': '/mnt/sdcard/rv_collect/008',
      'results': const [],
      'adc_baseline': {
        'version': 1,
        'supported': true,
        'busy': false,
        'target_frames': 10,
        'left': {
          'present': true,
          'serial': 'FL01',
          'frames': 10,
          'saved': true,
        },
        'right': {
          'present': true,
          'serial': 'FR01',
          'frames': 10,
          'saved': true,
        },
      },
      'glove_init': {
        'version': 1,
        'policy': 'sdk75',
        'can_record': true,
        'reason': 'ready',
        'left': {
          'present': true,
          'state': 'ready',
          'ready': true,
          'ready_count': 1,
          'fresh_count': 1,
          'age_ms': 0,
          'kind': 'fingertip',
          'sync_mode': 'fsin',
        },
        'right': {
          'present': true,
          'state': 'ready',
          'ready': true,
          'ready_count': 1,
          'fresh_count': 1,
          'age_ms': 0,
          'kind': 'fingertip',
          'sync_mode': 'fsin',
        },
      },
    },
  };
}

void main() {
  test('isBoardName recognizes stouch-conllect-ID and legacy board prefixes', () {
    expect(isBoardName('stouch-conllect-40eec9'), isTrue);
    expect(isBoardName('stouch-conllect-001'), isTrue);
    expect(isBoardName('STOUCH-CONLLECT-A1'), isTrue);
    expect(isBoardName('rv1126_4279976cd340eec9'), isTrue);
    expect(isBoardName('ego_board_1'), isTrue);
    expect(isBoardName('RandomHeadphones'), isFalse);
    expect(isBoardName(''), isFalse);
  });

  test('BLE CONTROL v3 encodes 14-byte custom selection packet', () {
    final id = [1, 2, 3, 4, 5, 6, 7, 8];
    final packet = encodeCustomControlCommand(
      'start',
      id,
      deviceMask: 0x010B,
      flags: 0x05,
      catalogRev: 9,
    );
    expect(packet.length, 14);
    expect(isValidControlPacket(packet), isTrue);
    expect(packet[0], 3);
    expect(packet[1], 1);
    expect(packet.sublist(2, 10), id);
    expect(packet[10], 0x0B);
    expect(packet[11], 0x01);
    expect(packet[12], 0x05);
    expect(packet[13], 9);
  });

  test('validateCustomSelection enforces PC parity rules', () {
    const ego = SelectableDevice(
      index: 0,
      id: 'ego:1',
      type: 'ego_yctc',
      label: 'Ego 双目',
    );
    const umi1 = SelectableDevice(
      index: 1,
      id: 'umi:1',
      type: 'umi',
      label: '夹爪 1',
    );
    const umi2 = SelectableDevice(
      index: 2,
      id: 'umi:2',
      type: 'umi',
      label: '夹爪 2',
    );
    const fingerL = SelectableDevice(
      index: 3,
      id: 'finger:L',
      type: 'fingertip',
      label: '左指套',
    );
    const all = [ego, umi1, umi2, fingerL];

    expect(
      validateCustomSelection(
        devices: all,
        selectedIds: {},
        syncMode: CustomSyncMode.hardware,
      ).valid,
      isFalse,
    );
    // Finger only without Ego is valid!
    final fingerOnly = validateCustomSelection(
      devices: all,
      selectedIds: {'finger:L'},
      syncMode: CustomSyncMode.hardware,
    );
    expect(fingerOnly.valid, isTrue);
    expect(fingerOnly.mask, 1 << 3);
    expect(fingerOnly.syncSource, isNull);

    // Dual UMI without Ego is rejected!
    final dualUmiNoEgo = validateCustomSelection(
      devices: all,
      selectedIds: {'umi:1', 'umi:2'},
      syncMode: CustomSyncMode.hardware,
    );
    expect(dualUmiNoEgo.valid, isFalse);
    expect(dualUmiNoEgo.error, contains('Ego'));

    // Single UMI uses its internal stereo as the single sync source
    final singleUmi = validateCustomSelection(
      devices: all,
      selectedIds: {'umi:1'},
      syncMode: CustomSyncMode.software,
      sourceDeviceId: 'umi:1',
    );
    expect(singleUmi.valid, isTrue);
    expect(singleUmi.syncSource?.id, 'umi:1');
    expect(singleUmi.flags, 2 | (2 << 2) | (1 << 4));

    // RecordingEntry parses optional size_bytes and formats duration & size cleanly
    final entryWithSize = RecordingEntry.fromJson({
      'directory': '007',
      'index': 7,
      'duration_ms': 135000,
      'size_bytes': 195454566,
      'profile': 'ego_glove',
      'path': '/mnt/sdcard/rv_collect/007',
      'active': false,
      'partial': false,
      'completion': 'complete',
    });
    expect(entryWithSize.sizeText, '186.4 MB');
    expect(entryWithSize.durationText, '00:02:15');
    expect(formatRecordingSize(null), '大小未知');
    expect(formatRecordingSize(512), '512 B');
    expect(formatRecordingSize(2048), '2.0 KB');
    expect(formatRecordingSize(2 * 1024 * 1024 * 1024), '2.00 GB');
  });

  test(
    'Device combinations match the SDK mixed-module rule',
    () {
      const devices = [
        SelectableDevice(index: 0, id: 'ego', type: 'ego_yctc', label: 'Ego'),
        SelectableDevice(index: 1, id: 'glove', type: 'glove', label: '手套'),
        SelectableDevice(index: 2, id: 'finger', type: 'fingertip', label: '指套'),
        SelectableDevice(index: 3, id: 'wrist', type: 'decxin', label: '腕部相机'),
      ];
      CustomSelectionValidation check(Set<String> ids) => validateCustomSelection(
        devices: devices,
        selectedIds: ids,
        syncMode: CustomSyncMode.hardware,
      );
      expect(check({'ego', 'glove', 'finger'}).valid, isFalse);
      expect(check({'ego', 'glove', 'wrist'}).valid, isTrue);
      expect(check({'glove', 'wrist'}).valid, isFalse);
    },
  );

  test(
    'MonitorController sends CONTROL v3 on custom selection while keeping baseline & preview',
    () async {
      final transport = FakeTransport()..sendOnConnect = false;
      final controller = MonitorController(transport: transport);
      addTearDown(controller.dispose);

      const dev = NearbyDevice(
        id: 'AA:BB:CC:DD:EE:01',
        name: 'stouch-conllect-001',
        rssi: -50,
        target: true,
      );
      final connectFuture = controller.connect(dev);
      await Future<void>.delayed(Duration.zero);
      transport.emitJson(
        _customBoardStatus(deviceName: 'stouch-conllect-001', seq: 1),
      );
      await connectFuture;

      expect(controller.customSelectionSupported, isTrue);
      expect(controller.selectableDevices.length, 4);
      // Initially all 4 devices are selected
      expect(controller.customSelectionValidation.selectedCount, 4);

      expect(controller.canStartRecording, isFalse);
      // Keep Ego (0) and wrist camera (3), a combination supported by the SDK.
      controller.toggleSelectableDevice('finger:L');
      controller.toggleSelectableDevice('finger:R');
      expect(controller.customSelectionValidation.mask, (1 << 0) | (1 << 3));

      // Preview still exposes all connected camera groups
      expect(controller.availablePreviewGroups, containsAll(['ego', 'hand_rgb1']));

      // Baseline capture remains available regardless of custom selection!
      expect(controller.canCollectBaseline, isTrue);

      // Start recording sends 14-byte CONTROL v3 packet with exact bitmask & rev
      controller.setCustomSyncMode(CustomSyncMode.software);
      final startFuture = controller.startRecording();
      await Future<void>.delayed(Duration.zero);
      expect(transport.writes.length, 1);
      final pkt = transport.writes.single;
      expect(pkt.length, 14);
      expect(pkt[0], 3);
      expect(pkt[1], 1);
      expect(pkt[10] | (pkt[11] << 8), (1 << 0) | (1 << 3));
      expect(pkt[12], 2 | (2 << 2) | (0 << 4)); // software sync + explicit source index 0 (ego)
      expect(pkt[13], 3); // catalog_rev

      await controller.disconnect();
      await startFuture;
    },
  );

  test('Starting with one wrist camera sends software mode by default', () async {
    final transport = FakeTransport()..sendOnConnect = false;
    final controller = MonitorController(transport: transport);
    addTearDown(controller.dispose);
    const board = NearbyDevice(
      id: 'AA:BB:CC:DD:EE:01',
      name: 'stouch-conllect-001',
      rssi: -50,
      target: true,
    );
    final connecting = controller.connect(board);
    await Future<void>.delayed(Duration.zero);
    final status = _customBoardStatus(deviceName: board.name, seq: 1);
    final devices = status['selectable_devices'] as List<Map<String, dynamic>>;
    status['selectable_devices'] = devices.where((d) => d['t'] == 'decxin').toList();
    transport.emitJson(status);
    await connecting;

    expect(controller.customSyncMode, CustomSyncMode.hardware);
    final recording = controller.startRecording();
    await Future<void>.delayed(Duration.zero);
    final packet = transport.writes.single;
    expect(packet[10] | (packet[11] << 8), 1 << 3);
    expect(packet[12], CustomSyncMode.software.wireBits);
    await controller.disconnect();
    await recording;
  });

  test('Toggling selection syncs CONTROL v3 select packet without locking UI', () async {
    final transport = FakeTransport()..sendOnConnect = false;
    final controller = MonitorController(transport: transport);
    addTearDown(controller.dispose);

    const dev = NearbyDevice(
      id: 'AA:BB:CC:DD:EE:01',
      name: 'stouch-conllect-001',
      rssi: -50,
      target: true,
    );
    final connectFuture = controller.connect(dev);
    await Future<void>.delayed(Duration.zero);
    transport.emitJson(
      _customBoardStatus(deviceName: 'stouch-conllect-001', seq: 1),
    );
    await connectFuture;
    expect(transport.writes, isEmpty);

    // Toggling finger:L + finger:R rapidly should debounce into one select packet.
    controller.toggleSelectableDevice('finger:L');
    controller.toggleSelectableDevice('finger:R');
    controller.setCustomSyncMode(CustomSyncMode.software);
    expect(controller.commandPending, isFalse);
    expect(controller.commandResult, isNull);
    expect(transport.writes, isEmpty);

    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(transport.writes.length, 1);
    final pkt = transport.writes.single;
    expect(pkt.length, 14);
    expect(pkt[0], 3);
    expect(pkt[1], 4); // select_custom
    expect(pkt[10] | (pkt[11] << 8), (1 << 0) | (1 << 3));
    expect(pkt[12], 2 | (2 << 2) | (0 << 4));
    expect(pkt[13], 3);
    expect(controller.commandPending, isFalse);
    expect(controller.commandResult, isNull);

    // Invalid selection (0 selected) must NOT emit select packet.
    controller.selectAllSelectableDevices(false);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(transport.writes.length, 1);

    await controller.disconnect();
  });

  test('Rapid toggle followed immediately by start cancels pending select and sends only start', () async {
    final transport = FakeTransport()..sendOnConnect = false;
    final controller = MonitorController(transport: transport);
    addTearDown(controller.dispose);

    const dev = NearbyDevice(
      id: 'AA:BB:CC:DD:EE:01',
      name: 'stouch-conllect-001',
      rssi: -50,
      target: true,
    );
    final connectFuture = controller.connect(dev);
    await Future<void>.delayed(Duration.zero);
    transport.emitJson(
      _customBoardStatus(deviceName: 'stouch-conllect-001', seq: 1),
    );
    await connectFuture;

    controller.toggleSelectableDevice('finger:L');
    controller.toggleSelectableDevice('finger:R');
    final startFuture = controller.startRecording();
    await Future<void>.delayed(const Duration(milliseconds: 350));

    expect(transport.writes.length, 1);
    final pkt = transport.writes.single;
    expect(pkt[0], 3);
    expect(pkt[1], 1); // start_custom
    expect(pkt[10] | (pkt[11] << 8), (1 << 0) | (1 << 3));

    await controller.disconnect();
    await startFuture;
  });

  test('Initial connect restores saved board custom_selection without redundant select write', () async {
    final transport = FakeTransport()..sendOnConnect = false;
    final controller = MonitorController(transport: transport);
    addTearDown(controller.dispose);

    const dev = NearbyDevice(
      id: 'AA:BB:CC:DD:EE:01',
      name: 'stouch-conllect-001',
      rssi: -50,
      target: true,
    );
    final status = _customBoardStatus(
      deviceName: 'stouch-conllect-001',
      seq: 1,
      catalogRev: 3,
      customSelection: {
        'version': 1,
        'device_ids': ['ego:1', 'decxin:1'],
        'summary': 'Ego 双目 + 腕部相机 1',
        'sync_mode': 'software',
        'source_mode': 'explicit',
        'source_index': 0,
        'mask': (1 << 0) | (1 << 3),
        'flags': 2 | (2 << 2) | (0 << 4),
        'rev': 3,
      },
    );
    final connectFuture = controller.connect(dev);
    await Future<void>.delayed(Duration.zero);
    transport.emitJson(status);
    await connectFuture;

    expect(controller.selectedDeviceIds, {'ego:1', 'decxin:1'});
    expect(controller.customSyncMode, CustomSyncMode.software);
    expect(controller.customSourceDeviceId, 'ego:1');

    // Selecting already-synced option or waiting debounce emits zero packets.
    controller.setCustomSourceDeviceId('ego:1');
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(transport.writes, isEmpty);

    await controller.disconnect();
  });

  testWidgets(
    'MultiBoardManager connects two boards concurrently, switches cleanly, and renders free selector',
    (tester) async {
      final transports = <_AuxFakeTransport>[];
      final manager = MultiBoardManager(
        transportFactory: () {
          final t = _AuxFakeTransport()..sendOnConnect = false;
          transports.add(t);
          return t;
        },
      );
      final prefs = AppPreferences(language: AppLanguage.chinese);

      await tester.pumpWidget(MonitorApp(manager: manager, prefs: prefs));
      await tester.pump();

      const board1 = NearbyDevice(
        id: 'AA:00:00:00:00:01',
        name: 'stouch-conllect-001',
        rssi: -45,
        target: true,
      );
      const board2 = NearbyDevice(
        id: 'AA:00:00:00:00:02',
        name: 'stouch-conllect-002',
        rssi: -52,
        target: true,
      );

      // Connect board 1
      final f1 = manager.connectBoard(board1);
      await tester.pump();
      transports[1].emitJson(
        _customBoardStatus(
          deviceName: 'stouch-conllect-001',
          seq: 1,
          state: 'IDLE',
        ),
      );
      await f1;
      await tester.pump();

      // Connect board 2 while board 1 stays connected!
      final f2 = manager.connectBoard(board2);
      await tester.pump();
      transports[2].emitJson(
        _customBoardStatus(
          deviceName: 'stouch-conllect-002',
          seq: 1,
          state: 'RECORDING',
          customSelection: {'summary': 'Ego 双目 + 左指套'},
        ),
      );
      await f2;
      await tester.pump();

      expect(manager.boards.length, 2);
      expect(manager.slotFor(board1.id)!.controller.connected, isTrue);
      expect(manager.slotFor(board2.id)!.controller.connected, isTrue);
      expect(manager.activeBoardId, board2.id);

      // Switcher bar displays both boards
      expect(find.byKey(const ValueKey('board_switcher_bar')), findsOneWidget);
      expect(find.text('stouch-conllect-001'), findsOneWidget);
      expect(find.text('stouch-conllect-002'), findsOneWidget);
      expect(find.text('Ego 双目 + 左指套'), findsOneWidget);

      // Tap board 1 in switcher -> switches immediately while board 2 stays recording
      await tester.tap(find.byKey(ValueKey('switch_board_${board1.id}')));
      await tester.pump();
      expect(manager.activeBoardId, board1.id);
      expect(
        find.byKey(const ValueKey('free_device_selector_card')),
        findsOneWidget,
      );
      expect(find.text('Ego 双目'), findsOneWidget);
      expect(find.text('左指套'), findsOneWidget);
      expect(find.text('腕部相机 1'), findsOneWidget);
      expect(find.text('设备预览'), findsOneWidget);
      expect(find.text('设备基线'), findsOneWidget);
      expect(find.text('同步设置'), findsOneWidget);

      // Expand sync settings
      final paramsFinder = find.byKey(const ValueKey('advanced_capture_params'));
      await tester.ensureVisible(paramsFinder);
      await tester.pumpAndSettle();
      await tester.tap(paramsFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source_device_ego:1')), findsOneWidget);
      expect(find.byKey(const ValueKey('sync_mode_hardware')), findsOneWidget);
      expect(find.byKey(const ValueKey('sync_mode_software')), findsOneWidget);

      // Tap quick preview card -> opens preview bottom sheet with enabled button
      final previewCard = find.byKey(const ValueKey('quick_preview_card'));
      await tester.ensureVisible(previewCard);
      await tester.pumpAndSettle();
      await tester.tap(previewCard);
      await tester.pumpAndSettle();
      final captureBtn = tester.widget<FilledButton>(
        find.byKey(const ValueKey('capture_preview')),
      );
      expect(captureBtn.onPressed, isNotNull);
      Navigator.of(tester.element(find.byKey(const ValueKey('capture_preview')))).pop();
      await tester.pumpAndSettle();

      // Disconnect board 1 -> board 2 stays connected and becomes active
      await manager.disconnectBoard(board1.id);
      await tester.pump();
      expect(manager.boards.length, 1);
      expect(manager.activeBoardId, board2.id);
      expect(manager.slotFor(board2.id)!.controller.connected, isTrue);

      await tester.pumpWidget(const SizedBox());
      manager.dispose();
      prefs.dispose();
    },
  );

  testWidgets(
    'Zero sensors never shows fake ego/glove/wrist mode cards (disconnected, legacy, or v3 board)',
    (tester) async {
      final transports = <_AuxFakeTransport>[];
      final manager = MultiBoardManager(
        transportFactory: () {
          final t = _AuxFakeTransport()..sendOnConnect = false;
          transports.add(t);
          return t;
        },
      );
      final prefs = AppPreferences(language: AppLanguage.chinese);

      await tester.pumpWidget(MonitorApp(manager: manager, prefs: prefs));
      await tester.pump();

      // 1. Disconnected: clean empty state, no fake cards
      expect(find.text('未连接采集盒'), findsOneWidget);
      expect(find.text('ego 录制'), findsNothing);
      expect(find.text('手套录制'), findsNothing);
      expect(find.text('手套＋腕部'), findsNothing);

      // 2. Connect to legacy board sending placeholder recording_options with zero attached sensors
      const oldBoard = NearbyDevice(
        id: 'AA:00:00:00:00:99',
        name: 'rv1126_old',
        rssi: -50,
        target: true,
      );
      final fOld = manager.connectBoard(oldBoard);
      await tester.pump();
      transports[1].emitJson({
        'device': 'rv1126_old',
        'seq': 1,
        'ts': '2026-12-01T02:00:00Z',
        'state': 'IDLE',
        'sd': {'mounted': true, 'free_gb': 40.0, 'writable': true},
        'camera': {'connected': false},
        'gloves': {'connected': 0, 'left': {'connected': false}, 'right': {'connected': false}},
        'hand_rgb': {'connected': 0, 'required': 2},
        'umi_count': 0,
        'recording_options': [
          {'id': 'ego', 'title': '单 ego', 'ready': false, 'reason': '等待 ego 相机'},
          {'id': 'ego_glove', 'title': 'ego＋手套', 'ready': false, 'reason': '等待 ego 相机'},
          {'id': 'ego_glove_wrist', 'title': 'ego＋手套＋腕部', 'ready': false, 'reason': '等待 ego 相机'},
        ],
        'control': {
          'supported': true,
          'version': 1,
          'profiles': true,
          'state': 'IDLE',
          'results': const [],
        },
      });
      await fOld;
      await tester.pump();

      expect(find.text('未识别到传感器，请检查 USB 连接'), findsOneWidget);
      expect(find.text('ego 录制'), findsNothing);
      expect(find.text('手套录制'), findsNothing);
      expect(find.text('手套＋腕部'), findsNothing);

      // 3. Connect to v3 board with empty selectable_devices
      const newBoard = NearbyDevice(
        id: 'AA:00:00:00:00:88',
        name: 'stouch-conllect-9b7c15',
        rssi: -48,
        target: true,
      );
      final fNew = manager.connectBoard(newBoard);
      await tester.pump();
      transports[2].emitJson(
        _customBoardStatus(
          deviceName: 'stouch-conllect-9b7c15',
          seq: 1,
          selectableDevices: const [],
        ),
      );
      await fNew;
      await tester.pump();

      expect(find.text('未识别到传感器，请检查 USB 连接'), findsOneWidget);
      expect(find.text('ego 录制'), findsNothing);
      expect(find.text('手套录制'), findsNothing);
      expect(find.text('手套＋腕部'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      manager.dispose();
      prefs.dispose();
    },
  );

  test(
    'Switching selected Ego clears cached ego preview and flushes select_custom before immediate preview',
    () async {
      final transport = _OrderedAuxFakeTransport()..sendOnConnect = false;
      final controller = MonitorController(transport: transport);
      addTearDown(controller.dispose);

      const dev = NearbyDevice(
        id: 'AA:BB:CC:DD:EE:02',
        name: 'stouch-conllect-851b13',
        rssi: -46,
        target: true,
      );
      final dualEgos = [
        {
          'i': 0,
          'id': 'ego:1',
          't': 'ego_yctc',
          'l': 'Ego 双目 1',
          's': '',
          'sn': 'ZXCZ-1',
          'r': true,
          'pg': 'ego',
        },
        {
          'i': 1,
          'id': 'ego:2',
          't': 'ego_yctc',
          'l': 'Ego 双目 2',
          's': '',
          'sn': 'ZXCZ-2',
          'r': true,
          'pg': '',
        },
      ];
      final connecting = controller.connect(dev);
      await Future<void>.delayed(Duration.zero);
      transport.emitJson(
        _customBoardStatus(
          deviceName: 'stouch-conllect-851b13',
          seq: 1,
          catalogRev: 2,
          selectableDevices: dualEgos,
        ),
      );
      await connecting;

      expect(controller.selectedEgoDeviceId, 'ego:1');
      expect(controller.activePreviewEgoLabel, 'Ego 双目 1');

      await controller.tools.capturePreview('ego.yctc');
      expect(controller.tools.preview, isNotNull);
      expect(controller.tools.previewImageTarget, 'ego.yctc');
      expect(transport.writes, isEmpty);

      transport.callOrder.clear();
      controller.toggleSelectableDevice('ego:2');
      expect(controller.selectedEgoDeviceId, 'ego:2');
      expect(controller.activePreviewEgoLabel, 'Ego 双目 2');
      expect(controller.tools.preview, isNull);
      expect(controller.tools.previewImageTarget, isNull);

      // Immediately preview within the 250ms debounce window: select_custom must flush before auxiliary preview.
      await controller.tools.capturePreview('ego.yctc');
      expect(transport.writes.length, 1);
      final pkt = transport.writes.single;
      expect(pkt[0], 3);
      expect(pkt[1], 4); // select_custom
      expect(pkt[10] | (pkt[11] << 8), 1 << 1);
      expect(pkt[13], 2);
      expect(transport.callOrder.indexOf('control:4'), lessThan(transport.callOrder.indexOf('aux:start')));
      expect(controller.tools.preview, isNotNull);
      expect(controller.tools.previewImageTarget, 'ego.yctc');

      await controller.disconnect();
    },
  );

  testWidgets(
    'PreviewPanel shows active Ego label when multiple Egos are connected',
    (tester) async {
      final tools = _FakePreviewTools();
      addTearDown(tools.dispose);
      final status = _customBoardStatus(
        deviceName: 'stouch-conllect-851b13',
        seq: 1,
        catalogRev: 2,
        selectableDevices: [
          {
            'i': 0,
            'id': 'ego:1',
            't': 'ego_yctc',
            'l': 'Ego 双目 1',
            's': '',
            'sn': 'ZXCZ-1',
            'r': true,
            'pg': 'ego',
          },
          {
            'i': 1,
            'id': 'ego:2',
            't': 'ego_yctc',
            'l': 'Ego 双目 2',
            's': '',
            'sn': 'ZXCZ-2',
            'r': true,
            'pg': '',
          },
        ],
        customSelection: {
          'version': 1,
          'device_ids': ['ego:2'],
          'labels': ['Ego 双目 2'],
          'summary': 'Ego 双目 2',
        },
      );

      await tester.pumpWidget(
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
                status: status,
                allowedGroups: const ['ego'],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Ego 双目 2'), findsOneWidget);
      expect(find.text('获取最新预览 · Ego 双目 2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('capture_preview')));
      await tester.pump();
      expect(tools.capturedTargets, ['ego.yctc']);
      expect(find.text('上次取图：Ego 双目 2'), findsOneWidget);
    },
  );
}

class _FakePreviewTools extends BoardToolsController {
  _FakePreviewTools() : super(null) {
    allowed = true;
    supported = true;
  }

  final List<String> capturedTargets = [];

  @override
  Future<void> capturePreview(String target) async {
    capturedTargets.add(target);
    previewImageTarget = target;
    preview = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
    );
    notifyListeners();
  }
}
