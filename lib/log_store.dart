// 文件职责（阅读导航）
// 保存与导出手机接收日志，用于追踪消息与实际状态。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'protocol.dart';

/// Serialized filesystem operations keep headers, sessions and exports coherent.
class SessionLog {
  SessionLog({this.directoryProvider});
  final Future<Directory> Function()? directoryProvider;
  File? _csv, _jsonl;
  bool _active = false;
  Future<void> _tail = Future<void>.value();
  String? get path => _csv?.parent.path;
  bool get available => _csv != null && _jsonl != null;
  final List<String> completedPaths = [];
  Future<T> _queue<T>(Future<T> Function() action) {
    final task = _tail.then((_) => action());
    _tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<void> start(bool simulated) => _queue(() async {
    _active = false;
    final base =
        await (directoryProvider?.call() ?? getApplicationDocumentsDirectory());
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
    final dir = Directory(
      '${base.path}/sessions/${simulated ? "SIM" : "BLE"}_$stamp',
    );
    await dir.create(recursive: true);
    final csv = File('${dir.path}/status.csv'),
        jsonl = File('${dir.path}/status.jsonl');
    await csv.writeAsString('\uFEFF${csvLine(csvFields)}\r\n', flush: true);
    await jsonl.writeAsString('', flush: true);
    _csv = csv;
    _jsonl = jsonl;
    _active = true;
    completedPaths.add(dir.path);
  });
  Future<void> append(BoardStatus status, DateTime received, bool simulated) =>
      _queue(() async {
        if (!_active || _csv == null || _jsonl == null) return;
        final fields = flattenStatus(status, received);
        final row = csvLine(csvFields.map((k) => fields[k]).toList());
        final line = jsonEncode({
          ...status.raw,
          '_host_time': received.toUtc().toIso8601String(),
          '_source': simulated ? 'simulation' : 'ble',
        });
        try {
          await _csv!.writeAsString(
            '$row\r\n',
            mode: FileMode.append,
            flush: true,
          );
          await _jsonl!.writeAsString(
            '$line\n',
            mode: FileMode.append,
            flush: true,
          );
        } catch (_) {
          _active = false;
          rethrow;
        }
      });
  Future<void> stop() => _queue(() async {
    _active = false;
  });

  /// Copies both files inside one write barrier; sharing never reads live files.
  Future<List<File>> snapshot() => _queue(() async {
    if (!available) throw StateError('请先开启状态记录并接收数据');
    final dir = Directory(
      '${_csv!.parent.path}/exports/${DateTime.now().microsecondsSinceEpoch}',
    );
    await dir.create(recursive: true);
    return [
      await _csv!.copy('${dir.path}/status.csv'),
      await _jsonl!.copy('${dir.path}/status.jsonl'),
    ];
  });
  Future<void> export() async {
    final files = await snapshot();
    await SharePlus.instance.share(
      ShareParams(
        files: files.map((file) => XFile(file.path)).toList(),
        text:
            'RV1126 ${files.first.path.contains('SIM_') ? "模拟" : "BLE"} 状态日志（CSV + JSONL）',
      ),
    );
  }
}
