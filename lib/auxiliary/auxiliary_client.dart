// 低优先级扩展协议。目录和JPEG分片不能复用录制控制槽，也不能自动重放提交操作。
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

const auxiliaryWriteUuid = '12345678-1234-5678-1234-56789abcdef5';
const auxiliaryReadUuid = '12345678-1234-5678-1234-56789abcdef6';

abstract interface class AuxiliaryBleTransport {
  int get safeMtu;
  Future<void> writeAuxiliary(List<int> value);
  Future<List<int>> readAuxiliary();
}

class AuxiliaryClient {
  AuxiliaryClient(this.transport, {this.timeout = const Duration(seconds: 25)});
  final AuxiliaryBleTransport transport;
  final Duration timeout;
  final Uint8List _id = Uint8List.fromList(
    List.generate(8, (_) => Random.secure().nextInt(256)),
  );
  bool _cancelled = false, _started = false;
  int _size = 0;
  Future<void> _queue = Future.value();
  Future<T> _serialized<T>(Future<T> Function() f) {
    final task = _queue.then((_) => f());
    _queue = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  Uint8List _packet(int op, int offset, [List<int> payload = const []]) {
    final p = Uint8List(16 + payload.length)
      ..[0] = 1
      ..[1] = op;
    p.setRange(2, 10, _id);
    ByteData.sublistView(p)
      ..setUint32(10, offset, Endian.little)
      ..setUint16(14, _size, Endian.little);
    p.setRange(16, p.length, payload);
    return p;
  }

  void _check() {
    if (_cancelled) throw StateError('操作已取消，迟到结果已丢弃');
  }

  Future<Map<String, dynamic>> request(
    Map<String, dynamic> value, {
    void Function(int, int)? onProgress,
  }) async {
    if (_started) throw StateError('同一请求不能重复提交');
    _started = true;
    _size = min(transport.safeMtu - 3, 512);
    if (_size < 64) throw StateError('蓝牙MTU太小，请断开重连后使用扩展功能');
    if (_id.every((v) => v == 0)) _id[0] = 1;
    try {
      return await _request(value, onProgress).timeout(timeout);
    } finally {
      await cancel();
    }
  }

  Future<Map<String, dynamic>> _request(
    Map<String, dynamic> value,
    void Function(int, int)? progress,
  ) async {
    final data = utf8.encode(jsonEncode({'version': 1, ...value}));
    if (data.isEmpty || data.length > 1024) throw ArgumentError('请求过长');
    for (var off = 0; off < data.length;) {
      _check();
      final end = min(off + _size - 16, data.length);
      await _serialized(
        () => transport.writeAuxiliary(_packet(1, off, data.sublist(off, end))),
      );
      off = end;
    }
    _check();
    await _serialized(() => transport.writeAuxiliary(_packet(4, data.length)));
    final output = BytesBuilder(copy: false);
    int? total;
    while (true) {
      _check();
      final bytes = await _serialized(() async {
        _check();
        await transport.writeAuxiliary(_packet(3, output.length));
        _check();
        return Uint8List.fromList(await transport.readAuxiliary());
      });
      _check();
      if (bytes.length < 18 ||
          bytes.length > _size ||
          bytes[0] != 1 ||
          !List.generate(8, (i) => bytes[i + 2] == _id[i]).every((v) => v)) {
        throw const FormatException('扩展响应ID或长度无效');
      }
      final header = ByteData.sublistView(bytes),
          offset = ByteData.sublistView(bytes).getUint32(10, Endian.little);
      final size = header.getUint32(14, Endian.little);
      if (bytes[1] >= 0x80) {
        const errors = {
          1: '请求格式无效',
          2: '采集盒正忙，请稍后重试',
          3: '采集盒不在空闲状态',
          4: '相机或预览功能不可用',
          5: '采集盒取图超时',
          6: '预览图像编码失败',
          7: '请求已失效，请重试',
          8: '预览传输已过期，请重试',
        };
        final code = bytes[1] - 0x80;
        throw StateError('采集盒拒绝请求：${errors[code] ?? "未知错误"}（$code）');
      }
      if (bytes[1] == 0x10) {
        if (bytes.length != 18 ||
            offset != 0 ||
            size != 0 ||
            output.length != 0) {
          throw const FormatException('等待响应无效');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        continue;
      }
      if (bytes[1] != 0x11 ||
          size == 0 ||
          size > 131072 ||
          offset != output.length ||
          bytes.length == 18 ||
          offset + bytes.length - 18 > size ||
          total != null && total != size) {
        throw const FormatException('扩展分片越界或总长度发生变化');
      }
      total = size;
      output.add(bytes.sublist(18));
      progress?.call(output.length, size);
      // 每片结束让出事件循环，开始/停止和主动取消可以抢占下一次传输。
      await Future<void>.delayed(Duration.zero);
      if (output.length == total) {
        final v = jsonDecode(utf8.decode(output.takeBytes()));
        if (v is! Map<String, dynamic>) throw const FormatException('扩展响应不是对象');
        return v;
      }
    }
  }

  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    if (!_started || _size < 64) return;
    try {
      await _serialized(
        () => transport.writeAuxiliary(_packet(2, 0)),
      ).timeout(const Duration(seconds: 2));
    } catch (_) {
      /*仅清理，不重发录制/设置操作。*/
    }
  }
}
