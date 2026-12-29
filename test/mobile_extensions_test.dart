// 不依赖蓝牙硬件：模拟真实分片协议，验证取消、分片损坏、目录语义和权威计时。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:rv1126_monitor/auxiliary/auxiliary_client.dart';
import 'package:rv1126_monitor/auxiliary/board_tools_controller.dart';
import 'package:rv1126_monitor/recording/recording_elapsed.dart';
import 'package:rv1126_monitor/recordings/recordings_client.dart';
import 'package:rv1126_monitor/preview/preview_client.dart';

class Wire implements AuxiliaryBleTransport {
  @override
  int safeMtu = 67;
  final requestBytes = <int>[];
  final writes = <List<int>>[];
  int commits = 0, offset = 0, reads = 0;
  List<int>? id;
  bool pending = false, badId = false, badOffset = false, badTotal = false;
  Completer<void>? readGate;
  Map<String, dynamic> reply = {
    'ok': true,
    'data': {'version': 1, 'items': [], 'has_more': false, 'next_before': null},
  };
  @override
  Future<void> writeAuxiliary(List<int> p) async {
    writes.add(List.of(p));
    id = p.sublist(2, 10);
    final n = ByteData.sublistView(
      Uint8List.fromList(p),
    ).getUint32(10, Endian.little);
    if (p[1] == 1) {
      expect(n, requestBytes.length);
      requestBytes.addAll(p.sublist(16));
    }
    if (p[1] == 4) commits++;
    if (p[1] == 3) offset = n;
  }

  @override
  Future<List<int>> readAuxiliary() async {
    reads++;
    if (readGate != null) await readGate!.future;
    final bytes = utf8.encode(jsonEncode(reply)),
        p = Uint8List(18)
          ..[0] = 1
          ..[1] = pending ? 0x10 : 0x11;
    p.setRange(2, 10, id!);
    if (badId) p[2] ^= 1;
    ByteData.sublistView(p)
      ..setUint32(
        10,
        pending
            ? 0
            : badOffset
            ? offset + 1
            : offset,
        Endian.little,
      )
      ..setUint32(
        14,
        pending ? 0 : bytes.length + (badTotal && offset > 0 ? 1 : 0),
        Endian.little,
      );
    return [
      ...p,
      if (!pending)
        ...bytes.sublist(offset, (offset + 46).clamp(0, bytes.length)),
    ];
  }
}

void main() {
  test('权威计时只在RECORDING插值，三秒封顶，重启与新episode隔离', () {
    var now = 0;
    final c = RecordingElapsed(monotonicMs: () => now);
    Map<String, dynamic> value(
      int ms, {
      String clock = 'a',
      String take = 'episode_001_noproc',
    }) => {
      'recording_clock_id': clock,
      'current_take': take,
      'path': '/data/$take',
      'elapsed_ms': ms,
    };
    c.update(value(0), 'ARMING');
    expect(c.milliseconds, isNull);
    c.update(value(1000), 'RECORDING');
    now = 1200;
    expect(c.milliseconds, 2200);
    now = 10000;
    expect(c.milliseconds, 4000);
    c.freeze();
    now = 20000;
    expect(c.milliseconds, 4000);
    c.update(value(15000), 'COMPLETE');
    expect(c.milliseconds, 15000);
    c.update(value(0, clock: 'b', take: 'episode_002_noproc'), 'ARMING');
    expect(c.milliseconds, isNull);
    c.update({}, 'RECORDING');
    expect(c.milliseconds, isNull);
  });
  test('有界请求分片和响应重组：提交恰好一次', () async {
    final w = Wire();
    final r = await AuxiliaryClient(
      w,
    ).request({'action': 'output', 'path': '/mnt/sdcard/${'目录' * 30}'});
    expect(r['ok'], true);
    expect(w.commits, 1);
    expect(w.writes.last[1], 2);
    final sent = jsonDecode(utf8.decode(w.requestBytes));
    expect(sent['action'], 'output');
    expect(w.writes.where((p) => p[1] == 1).length, greaterThan(1));
  });
  for (final kind in ['id', 'offset', 'total']) {
    test('拒绝错误$kind响应，不重发提交', () async {
      final w = Wire()
        ..badId = kind == 'id'
        ..badOffset = kind == 'offset'
        ..badTotal = kind == 'total';
      await expectLater(
        AuxiliaryClient(w).request({'action': 'catalog'}),
        throwsFormatException,
      );
      expect(w.commits, 1);
    });
  }
  test('MTU不足时不向板端发送任何请求', () async {
    final w = Wire()..safeMtu = 23;
    await expectLater(
      AuxiliaryClient(w).request({'action': 'catalog'}),
      throwsStateError,
    );
    expect(w.writes, isEmpty);
  });
  test('等待超时清理请求，不重发有副作用操作', () async {
    final w = Wire()..pending = true;
    await expectLater(
      AuxiliaryClient(
        w,
        timeout: const Duration(milliseconds: 20),
      ).request({'action': 'output', 'path': '/mnt/sdcard/data'}),
      throwsA(isA<TimeoutException>()),
    );
    expect(w.commits, 1);
    expect(w.writes.last[1], 2);
  });
  test('取消后丢弃迟到响应，目录缓存不被覆盖', () async {
    final w = Wire()..readGate = Completer<void>();
    final c = BoardToolsController(w);
    c.synchronize(
      permitted: true,
      available: true,
      board: 'a',
      root: '/mnt/sdcard/data',
    );
    final task = c.loadCatalog();
    while (w.reads == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    c.cancel();
    w.readGate!.complete();
    await task;
    expect(c.entries, isEmpty);
    expect(c.refreshedAt, isNull);
    expect(c.busy, false);
    c.dispose();
  });
  test('录制开始使在途目录请求失效，同时保留上次列表', () async {
    final w = Wire()..readGate = Completer<void>();
    final c = BoardToolsController(w);
    c.synchronize(
      permitted: true,
      available: true,
      board: 'a',
      root: '/mnt/sdcard/data',
    );
    final task = c.loadCatalog();
    while (w.reads == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    c.synchronize(
      permitted: false,
      available: true,
      board: 'a',
      root: '/mnt/sdcard/data',
    );
    expect(c.busy, false);
    w.readGate!.complete();
    await task;
    expect(c.refreshedAt, isNull);
    c.dispose();
  });
  test('目录按episode格式解析，不把未知时长当成零秒', () {
    final e = {
      'directory': 'episode_001_noproc',
      'index': 1,
      'duration_ms': null,
      'profile': 'grippers',
      'path': '/data/episode_001_noproc',
      'active': false,
      'partial': true,
    };
    expect(RecordingEntry.fromJson(e).durationText, '时长未知');
    expect(RecordingEntry.fromJson(e).completionText, '完整性未核验');
    expect(
      () => RecordingEntry.fromJson({...e, 'directory': '1'}),
      throwsFormatException,
    );
    expect(
      () => RecordingsPage.fromJson({
        'version': 1,
        'items': [e, e],
        'has_more': false,
        'next_before': null,
      }),
      throwsFormatException,
    );
  });
  test('预览JPEG边界与SHA256不一致必须拒绝', () {
    final jpeg = Uint8List.fromList([255, 216, 1, 2, 255, 217]);
    final data = {
      'jpeg_base64': base64Encode(jpeg),
      'sha256': sha256.convert(jpeg).toString(),
    };
    expect(decodePreview(data), jpeg);
    expect(
      () => decodePreview({...data, 'sha256': 'bad'}),
      throwsFormatException,
    );
  });
  test('SD卡保存目录仅允许在 /mnt/sdcard 范围内且正确提取与拼接子目录', () {
    expect(sdSubdirFromPath(''), 'rv_collect');
    expect(sdSubdirFromPath('/mnt/sdcard/rv_collect'), 'rv_collect');
    expect(sdSubdirFromPath('/mnt/sdcard/task/2026/'), 'task/2026');
    expect(sdSubdirFromPath('/mnt/sdcard'), '');
    expect(sdSubdirFromPath('/tmp/bad'), 'rv_collect');

    expect(validateSdSubdir('rv_collect'), isNull);
    expect(validateSdSubdir(''), isNull);
    expect(validateSdSubdir('2026_1201/left'), isNull);
    expect(validateSdSubdir('/mnt/sdcard/exp_01'), isNull);
    expect(validateSdSubdir('../etc'), isNotNull);
    expect(validateSdSubdir('a/../b'), isNotNull);
    expect(validateSdSubdir('/tmp/outside'), isNotNull);
    expect(validateSdSubdir('bad:name'), isNotNull);
    expect(validateSdSubdir(r'bad\slash'), isNotNull);

    expect(buildSdOutputPath('rv_collect'), '/mnt/sdcard/rv_collect');
    expect(buildSdOutputPath(''), '/mnt/sdcard');
    expect(buildSdOutputPath('exp/run1/'), '/mnt/sdcard/exp/run1');
    expect(buildSdOutputPath('/mnt/sdcard/exp_01'), '/mnt/sdcard/exp_01');
  });
}
