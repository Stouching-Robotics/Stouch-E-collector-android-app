import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/log_store.dart';
import 'package:rv1126_monitor/protocol.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'append waits for initialization; stop barriers reject subsequent writes',
    () async {
      final dir = await Directory.systemTemp.createTemp('rvlog_race_');
      final gate = Completer<Directory>();
      final store = SessionLog(directoryProvider: () => gate.future);
      try {
        final start = store.start(true);
        final append = store.append(
          BoardStatus.fromJson(sampleStatus(1)),
          DateTime.now(),
          true,
        );
        expect(store.available, false);
        gate.complete(dir);
        await start;
        await append;
        await store.stop();
        await store.append(
          BoardStatus.fromJson(sampleStatus(2)),
          DateTime.now(),
          true,
        );
        expect(
          await File('${store.path}/status.jsonl').readAsLines(),
          hasLength(1),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'export is immutable while later records append to live files',
    () async {
      final dir = await Directory.systemTemp.createTemp('rvlog_snapshot_');
      final store = SessionLog(directoryProvider: () async => dir);
      try {
        await store.start(false);
        await store.append(
          BoardStatus.fromJson(sampleStatus(1)),
          DateTime.now(),
          false,
        );
        final snapshot = store.snapshot();
        final append = store.append(
          BoardStatus.fromJson(sampleStatus(2)),
          DateTime.now(),
          false,
        );
        final files = await snapshot;
        await append;
        expect(await files[0].readAsLines(), hasLength(2));
        expect(await files[1].readAsLines(), hasLength(1));
        expect(
          await File('${store.path}/status.jsonl').readAsLines(),
          hasLength(2),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
  test('starting new session never truncates previous one', () async {
    final dir = await Directory.systemTemp.createTemp('rvlog_sessions_');
    final store = SessionLog(directoryProvider: () async => dir);
    try {
      await store.start(true);
      final old = store.path!;
      await store.append(
        BoardStatus.fromJson(sampleStatus(1)),
        DateTime.now(),
        true,
      );
      await store.start(false);
      await store.append(
        BoardStatus.fromJson(sampleStatus(7)),
        DateTime.now(),
        false,
      );
      expect(store.path, isNot(old));
      expect(
        jsonDecode(
          (await File('$old/status.jsonl').readAsLines()).single,
        )['seq'],
        1,
      );
      expect(
        jsonDecode(
          (await File('${store.path}/status.jsonl').readAsLines()).single,
        )['seq'],
        7,
      );
    } finally {
      await dir.delete(recursive: true);
    }
  });
  test('failed initialization does not expose half written session', () async {
    final dir = await Directory.systemTemp.createTemp('rvlog_failure_');
    final blocker = File('${dir.path}/not_a_directory');
    await blocker.writeAsString('x');
    final store = SessionLog(
      directoryProvider: () async => Directory(blocker.path),
    );
    try {
      await expectLater(
        store.start(false),
        throwsA(isA<FileSystemException>()),
      );
      expect(store.available, false);
      expect(store.path, null);
      await expectLater(store.snapshot(), throwsStateError);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
