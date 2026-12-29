// 数据浏览、目录设置、预览共用一个有界低优先级任务。连接或录制状态变化即作废旧结果。
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'auxiliary_client.dart';
import '../recordings/recordings_client.dart';
import '../preview/preview_client.dart';
import '../preview/legacy_preview.dart';

const sdCardMountRoot = '/mnt/sdcard';
const defaultSdRecordSubdir = 'rv_collect';

/// Extract editable SD card subdirectory from a full board output_root path.
String sdSubdirFromPath(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return defaultSdRecordSubdir;
  if (trimmed == sdCardMountRoot || trimmed == '$sdCardMountRoot/') return '';
  if (trimmed.startsWith('$sdCardMountRoot/')) {
    return trimmed
        .substring(sdCardMountRoot.length + 1)
        .replaceAll(RegExp(r'/+$'), '');
  }
  return defaultSdRecordSubdir;
}

/// Normalize a user-entered SD subdirectory (also tolerates pasting a full /mnt/sdcard/... path).
String normalizeSdSubdirInput(String rawInput) {
  var text = rawInput.trim();
  if (text == sdCardMountRoot || text == '$sdCardMountRoot/') return '';
  if (text.startsWith('$sdCardMountRoot/')) {
    text = text.substring(sdCardMountRoot.length + 1);
  }
  return text.replaceAll(RegExp(r'^/+|/+$'), '');
}

/// Validate that the user input stays strictly inside /mnt/sdcard with legal FAT32/exFAT names.
String? validateSdSubdir(String rawInput) {
  final raw = rawInput.trim();
  if (raw.contains('\\')) return '目录名不能包含反斜杠';
  if (raw.startsWith('/') &&
      raw != sdCardMountRoot &&
      !raw.startsWith('$sdCardMountRoot/')) {
    return '目录只能位于 SD 卡（$sdCardMountRoot）内';
  }
  final subdir = normalizeSdSubdirInput(raw);
  if (subdir.isEmpty) return null; // Empty means SD card root /mnt/sdcard
  if (sdCardMountRoot.length + 1 + subdir.length > 240) {
    return '目录路径过长（最多 240 字符）';
  }
  for (final code in subdir.codeUnits) {
    if (code < 32 || code == 127) return '目录名包含非法控制字符';
  }
  final forbidden = RegExp(r'[:*?"<>|]');
  for (final part in subdir.split('/')) {
    if (part.isEmpty || part == '.' || part == '..') {
      return '目录不能包含空段、"." 或 ".."';
    }
    if (part.length > 120) return '单级目录名过长';
    if (part.endsWith('.') || part.endsWith(' ')) {
      return '目录名不能以点号或空格结尾';
    }
    if (forbidden.hasMatch(part)) {
      return '目录名不能包含 : * ? " < > |';
    }
  }
  return null;
}

/// Compose the authoritative /mnt/sdcard/... path to submit to the capture box.
String buildSdOutputPath(String rawInput) {
  final subdir = normalizeSdSubdirInput(rawInput);
  return subdir.isEmpty ? sdCardMountRoot : '$sdCardMountRoot/$subdir';
}

class _LegacyPreviewTransport implements PreviewBleTransport {
  _LegacyPreviewTransport(this.transport);
  final AuxiliaryBleTransport transport;
  @override
  int get safeMtu => transport.safeMtu;
  @override
  Future<void> writePreview(List<int> value) => transport.writeAuxiliary(value);
  @override
  Future<List<int>> readPreview() => transport.readAuxiliary();
}

class BoardToolsController extends ChangeNotifier {
  BoardToolsController(this.transport, {this.onBeforePreview});
  final AuxiliaryBleTransport? transport;
  final Future<void> Function(String target)? onBeforePreview;
  AuxiliaryClient? _client;
  PreviewClient? _legacyClient;
  bool legacyPreview = false;
  int _generation = 0;
  bool _disposed = false, allowed = false, supported = false, busy = false;
  String? error, message;
  String activity = '', outputRoot = '', previewTarget = 'gripper1.rgb';
  int received = 0, total = 0;
  List<RecordingEntry> entries = [];
  bool hasMore = false;
  int? nextBefore;
  DateTime? refreshedAt;
  Uint8List? preview;
  String? previewBoard;
  String? previewImageTarget;
  DateTime? previewReceivedAt;
  int? previewSourceAgeMs;
  String? _board;
  void synchronize({
    required bool permitted,
    required bool available,
    bool legacyPreviewAvailable = false,
    required String? board,
    required String root,
  }) {
    final changed =
        board != _board ||
        (outputRoot.isNotEmpty && root.isNotEmpty && root != outputRoot);
    _board = board;
    allowed = permitted;
    supported = available && transport != null;
    legacyPreview = legacyPreviewAvailable && !supported && transport != null;
    if (root.isNotEmpty) outputRoot = root;
    if (changed) {
      cancel('设备或保存目录已变化');
      entries = [];
      hasMore = false;
      nextBefore = null;
      refreshedAt = null;
      preview = null;
      previewImageTarget = null;
      previewReceivedAt = null;
      previewSourceAgeMs = null;
      previewBoard = null;
    }
    if (!allowed && busy) cancel('板端不再空闲或连接已失效，旧结果已丢弃');
  }

  bool get canOperate => allowed && supported && !busy && !_disposed;
  bool get previewSupported => supported || legacyPreview;
  bool get canPreview => allowed && previewSupported && !busy && !_disposed;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void cancel([String reason = '已取消']) {
    final client = _client;
    _client = null;
    final legacy = _legacyClient;
    _legacyClient = null;
    if (legacy != null) unawaited(legacy.cancel());
    ++_generation;
    final wasBusy = busy;
    busy = false;
    if (wasBusy) message = reason;
    if (client != null) unawaited(client.cancel());
    _changed();
  }

  Future<Map<String, dynamic>?> _run(
    String label,
    Map<String, dynamic> request,
  ) async {
    if (!canOperate) return null;
    final token = ++_generation, client = AuxiliaryClient(transport!);
    _client = client;
    busy = true;
    activity = label;
    error = message = null;
    received = total = 0;
    _changed();
    try {
      final reply = await client.request(
        request,
        onProgress: (a, b) {
          if (token == _generation && !_disposed) {
            received = a;
            total = b;
            _changed();
          }
        },
      );
      if (token != _generation || _disposed) return null;
      if (reply['ok'] != true) {
        throw StateError(
          reply['message'] ?? reply['last_error'] ?? reply['code'] ?? '板端拒绝请求',
        );
      }
      return reply;
    } catch (e) {
      if (token == _generation && !_disposed) error = '$e';
      return null;
    } finally {
      if (token == _generation && !_disposed) {
        busy = false;
        _client = null;
        _changed();
      }
    }
  }

  Future<void> loadCatalog({bool more = false}) async {
    final before = more ? nextBefore : 0;
    if (more && (before == null || !hasMore)) return;
    final generation = _generation + 1;
    final r = await _run('读取录制目录', {'action': 'catalog', 'before': before});
    if (r == null || _disposed || generation != _generation) return;
    try {
      final page = RecordingsPage.fromJson(
        Map<String, dynamic>.from(r['data'] as Map),
        before: before ?? 0,
      );
      entries = more ? [...entries, ...page.items] : page.items;
      hasMore = page.hasMore;
      nextBefore = page.nextBefore;
      refreshedAt = DateTime.now();
      message = '已读取 ${entries.length} 条录制';
    } catch (e) {
      error = '$e';
    }
    _changed();
  }

  Future<void> saveOutput(String path) async {
    final token = _generation + 1;
    final r = await _run('保存目录设置', {'action': 'output', 'path': path});
    if (r == null || _disposed || token != _generation) return;
    final data = r['data'];
    if (data is Map && data['output_root'] is String) {
      final confirmed = (data['output_root'] as String).trim();
      if (confirmed.isNotEmpty) outputRoot = confirmed;
    }
    // 只根据采集盒匹配请求确认显示成功，随后等待状态推送刷新实际 output_root。
    message = '采集盒已确认保存目录';
    _changed();
  }

  void clearPreviewForTarget(String target) {
    final shouldClearImage = preview != null && previewImageTarget == target;
    final shouldCancelBusy = busy && previewTarget == target;
    if (!shouldClearImage && !shouldCancelBusy) return;
    if (shouldCancelBusy) {
      cancel('已切换预览设备，请重新获取预览');
    }
    preview = null;
    previewImageTarget = null;
    previewReceivedAt = null;
    previewSourceAgeMs = null;
    previewBoard = null;
    _changed();
  }

  Future<void> capturePreview(String target) async {
    if (!canPreview) return;
    if (onBeforePreview != null) {
      await onBeforePreview!(target);
      if (!canPreview) return;
    }
    if (legacyPreview) {
      if (const [
        'ego.yctc',
        'hand_rgb1.rgb',
        'hand_rgb2.rgb',
      ].contains(target)) {
        await _captureLegacyPreview(target);
      }
      return;
    }
    final token = _generation + 1;
    previewTarget = target;
    final r = await _run('获取单张预览', {'action': 'preview', 'target': target});
    if (r == null || _disposed || token != _generation) return;
    try {
      final data = Map<String, dynamic>.from(r['data'] as Map);
      if (data['target'] != target) throw const FormatException('预览通道不匹配');
      preview = decodePreview(data);
      previewImageTarget = target;
      previewReceivedAt = DateTime.now();
      // 帧龄由板端自己的单调时钟计算，不能用手机时间减板端时间。
      final age = data['source_age_ms'];
      previewSourceAgeMs = age is int && age >= 0 ? age : null;
      previewBoard = _board;
      message = '单张预览已更新';
    } catch (e) {
      error = '$e';
    }
    _changed();
  }

  Future<void> _captureLegacyPreview(String target) async {
    final client = PreviewClient(
      _LegacyPreviewTransport(transport!),
      target: target,
    );
    final token = ++_generation;
    _legacyClient = client;
    busy = true;
    activity = '获取单张预览';
    previewTarget = target;
    error = message = null;
    received = total = 0;
    _changed();
    try {
      final snapshot = await client.capture(
        onProgress: (receivedBytes, totalBytes) {
          if (token != _generation || _disposed) return;
          received = receivedBytes;
          total = totalBytes;
          _changed();
        },
      );
      if (token != _generation || _disposed) return;
      preview = snapshot.bytes;
      previewImageTarget = previewTarget;
      previewReceivedAt = snapshot.receivedAt;
      previewSourceAgeMs = null;
      previewBoard = _board;
      message = '单张预览已更新';
    } catch (e) {
      if (token == _generation && !_disposed) error = '$e';
    } finally {
      if (token == _generation && !_disposed) {
        busy = false;
        _legacyClient = null;
        _changed();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    super.dispose();
  }
}
