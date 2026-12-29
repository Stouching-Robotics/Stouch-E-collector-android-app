import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

const previewWriteUuid = '12345678-1234-5678-1234-56789abcdef5';
const previewReadUuid = '12345678-1234-5678-1234-56789abcdef6';

/// Opt-in capability: test/fixture transports must explicitly provide preview.
abstract interface class PreviewBleTransport {
  int get safeMtu;
  Future<void> writePreview(List<int> value);
  Future<List<int>> readPreview();
}

class PreviewSnapshot {
  const PreviewSnapshot(this.bytes, this.receivedAt);
  final Uint8List bytes;

  /// Local receive time, not a synchronized sensor exposure timestamp.
  final DateTime receivedAt;
}

class PreviewClient {
  PreviewClient(
    this.transport, {
    Random? random,
    this.timeout = const Duration(seconds: 60),
    this.pendingDelay = const Duration(milliseconds: 150),
    this.target = 'ego.yctc',
  }) : _random = random ?? Random.secure();
  final PreviewBleTransport transport;
  final Random _random;
  final Duration timeout, pendingDelay;
  final String target;
  int get _width => target == 'ego.yctc' ? 800 : 400;
  bool _cancelled = false, _started = false;
  Uint8List? _id;
  int _valueSize = 0;
  Future<void> _queue = Future.value();

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final next = _queue.then((_) => operation());
    _queue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Uint8List _request(int op, int offset) {
    final targeted = op == 1 && target != 'ego.yctc';
    final bytes = Uint8List(targeted ? 17 : 16);
    bytes[0] = targeted ? 2 : 1;
    bytes[1] = op;
    bytes.setRange(2, 10, _id!);
    final data = ByteData.sublistView(bytes);
    data.setUint32(10, offset, Endian.little);
    data.setUint16(14, _valueSize, Endian.little);
    if (targeted) {
      bytes[16] = switch (target) {
        'hand_rgb1.rgb' => 1,
        'hand_rgb2.rgb' => 2,
        _ => throw ArgumentError('未知预览通道'),
      };
    }
    return bytes;
  }

  Future<Uint8List> _exchange(
    int op,
    int offset,
    int expectedKind, {
    int? total,
    bool pending = false,
  }) => _serialized(() async {
    if (_cancelled) throw StateError('预览已取消');
    await transport
        .writePreview(_request(op, offset))
        .timeout(const Duration(seconds: 8));
    if (_cancelled) throw StateError('预览已取消');
    final bytes = Uint8List.fromList(
      await transport.readPreview().timeout(const Duration(seconds: 8)),
    );
    if (_cancelled) throw StateError('预览已取消');
    if (bytes.length < 18 || bytes.length > _valueSize || bytes[0] != 1) {
      throw const FormatException('预览响应头无效');
    }
    for (var i = 0; i < 8; i++) {
      if (bytes[2 + i] != _id![i]) throw const FormatException('收到其他/过期预览响应');
    }
    final header = ByteData.sublistView(bytes);
    if (bytes[1] >= 0x80) {
      const errors = {
        1: '请求格式无效',
        2: '板端正忙',
        3: '板端不在空闲状态',
        4: '相机或预览功能不可用',
        5: '板端取图超时',
        6: '图像格式无效',
        7: '预览请求已失效',
        8: '预览传输已过期',
      };
      final code = bytes[1] - 0x80;
      throw StateError('板端拒绝预览：${errors[code] ?? "未知错误"}（$code）');
    }
    if (pending && bytes[1] == 0x10) {
      if (bytes.length != 18 ||
          header.getUint32(10, Endian.little) != offset ||
          header.getUint32(14, Endian.little) != 0) {
        throw const FormatException('等待响应无效');
      }
      return Uint8List(0);
    }
    if (bytes[1] != expectedKind ||
        header.getUint32(10, Endian.little) != offset ||
        (total != null && header.getUint32(14, Endian.little) != total)) {
      throw const FormatException('预览分片类型/位置/总长度不匹配');
    }
    if (bytes.length == 18) throw const FormatException('预览分片为空');
    return bytes;
  });

  Future<PreviewSnapshot> capture({
    void Function(int received, int total)? onProgress,
  }) async {
    if (_started) throw StateError('同一个预览请求不得重复开始');
    _started = true;
    _valueSize = min(transport.safeMtu - 3, 512);
    if (_valueSize < 64) {
      throw StateError('蓝牙 MTU 太小，预览至少需要 MTU 67；请断开并重新连接后重试');
    }
    _id = Uint8List.fromList(List.generate(8, (_) => _random.nextInt(256)));
    try {
      return await _capture(onProgress).timeout(timeout);
    } catch (_) {
      unawaited(cancel());
      rethrow;
    }
  }

  Future<PreviewSnapshot> _capture(void Function(int, int)? progress) async {
    // START exactly once. A failed ACK never causes an automatic replay.
    await _serialized(() async {
      if (_cancelled) throw StateError('预览已取消');
      await transport
          .writePreview(_request(1, 0))
          .timeout(const Duration(seconds: 8));
    });
    final meta = BytesBuilder(copy: false);
    final pendingDeadline = DateTime.now().add(const Duration(seconds: 12));
    while (meta.length < 40) {
      final response = await _exchange(
        3,
        meta.length,
        0x11,
        total: 40,
        pending: true,
      );
      if (response.isEmpty) {
        if (DateTime.now().isAfter(pendingDeadline)) {
          throw TimeoutException('板端取图等待超时');
        }
        await Future<void>.delayed(pendingDelay);
        continue;
      }
      final payload = response.sublist(18);
      if (meta.length + payload.length > 40) {
        throw const FormatException('预览 META 超长');
      }
      meta.add(payload);
    }
    final metadata = meta.takeBytes();
    final view = ByteData.sublistView(metadata);
    final size = view.getUint32(4, Endian.little);
    if (view.getUint16(0, Endian.little) != _width ||
        view.getUint16(2, Endian.little) != 300 ||
        size < 4 ||
        size > 51200) {
      throw FormatException('预览必须为 $_width×300 JPEG，且不超过 50KB');
    }
    final jpeg = BytesBuilder(copy: false);
    progress?.call(0, size);
    while (jpeg.length < size) {
      final response = await _exchange(4, jpeg.length, 0x12, total: size);
      final payload = response.sublist(18);
      if (jpeg.length + payload.length > size) {
        throw const FormatException('JPEG 分片越界');
      }
      jpeg.add(payload);
      progress?.call(jpeg.length, size);
    }
    final bytes = jpeg.takeBytes();
    if (!_equal(sha256.convert(bytes).bytes, metadata.sublist(8))) {
      throw const FormatException('预览 SHA256 校验失败');
    }
    if (!_validJpeg(bytes, _width)) {
      throw const FormatException('JPEG 格式或实际尺寸不符合当前相机');
    }
    await cancel(); // Release server buffer after integrity verification.
    return PreviewSnapshot(bytes, DateTime.now());
  }

  static bool _equal(List<int> a, List<int> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);

  static bool _validJpeg(Uint8List bytes, int width) {
    if (bytes.length < 4 ||
        bytes[0] != 0xff ||
        bytes[1] != 0xd8 ||
        bytes[bytes.length - 2] != 0xff ||
        bytes.last != 0xd9) {
      return false;
    }
    var offset = 2;
    while (offset + 3 < bytes.length) {
      if (bytes[offset++] != 0xff) return false;
      while (offset < bytes.length && bytes[offset] == 0xff) {
        offset++;
      }
      if (offset >= bytes.length) return false;
      final marker = bytes[offset++];
      if (marker == 0xda || marker == 0xd9) return false;
      if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
      if (offset + 1 >= bytes.length) return false;
      final length = (bytes[offset] << 8) | bytes[offset + 1];
      if (length < 2 || offset + length > bytes.length) return false;
      if ([
        0xc0,
        0xc1,
        0xc2,
        0xc3,
        0xc5,
        0xc6,
        0xc7,
        0xc9,
        0xca,
        0xcb,
        0xcd,
        0xce,
        0xcf,
      ].contains(marker)) {
        return length >= 8 &&
            ((bytes[offset + 3] << 8) | bytes[offset + 4]) == 300 &&
            ((bytes[offset + 5] << 8) | bytes[offset + 6]) == width;
      }
      offset += length;
    }
    return false;
  }

  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    if (_id == null) return;
    try {
      await _serialized(
        () => transport.writePreview(_request(2, 0)),
      ).timeout(const Duration(seconds: 2));
    } catch (_) {
      /* Best effort only; never replay START or record control. */
    }
  }
}
