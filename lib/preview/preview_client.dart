// 只显示经过校验的单张JPEG；接收时间不是相机曝光时间，不参与录制同步。
import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

Uint8List decodePreview(Map<String, dynamic> v) {
  if (v['jpeg_base64'] is! String ||
      (v['jpeg_base64'] as String).length > 90000) {
    throw const FormatException('预览图片过大');
  }
  final b = base64Decode(v['jpeg_base64'] as String);
  if (b.length < 4 ||
      b.length > 65536 ||
      b[0] != 255 ||
      b[1] != 216 ||
      b[b.length - 2] != 255 ||
      b.last != 217 ||
      sha256.convert(b).toString() != v['sha256']) {
    throw const FormatException('预览JPEG或SHA256校验失败');
  }
  return b;
}
