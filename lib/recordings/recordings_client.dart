// 录制列表兼容原采集数字目录与 UMI episode 目录。
import '../recording/recording_elapsed.dart';

String formatRecordingSize(int? bytes) {
  if (bytes == null || bytes < 0) return '大小未知';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

class RecordingEntry {
  RecordingEntry.fromJson(Map<String, dynamic> v)
    : directory = v['directory'] as String,
      index = v['index'] as int,
      durationMs = (v['duration_ms'] as num?)?.toInt(),
      sizeBytes = (v['size_bytes'] as num?)?.toInt(),
      profile = v['profile'] as String,
      path = v['path'] as String,
      active = v['active'] as bool,
      partial = v['partial'] as bool,
      completion = v['completion'] as String? ?? 'unknown' {
    final match = RegExp(
      r'^(?:([0-9]{3,10})|episode_([0-9]{3,10})_noproc)$',
    ).firstMatch(directory);
    if (match == null ||
        int.parse(match[1] ?? match[2]!) != index ||
        index <= 0 ||
        durationMs != null && durationMs! < 0 ||
        sizeBytes != null && sizeBytes! < 0 ||
        !path.startsWith('/') ||
        !const [
          'active',
          'complete',
          'failed',
          'unknown',
        ].contains(completion)) {
      throw const FormatException('录制条目无效');
    }
  }
  final String directory, profile, path, completion;
  final int index;
  final int? durationMs;
  final int? sizeBytes;
  final bool active, partial;
  String get profileText =>
      const {
        'grippers': '夹爪1＋夹爪2',
        'grippers_ego': '夹爪＋ego',
        'ego_glove_wrist': 'ego＋手套＋腕部',
        'ego_wrist': 'ego＋腕部',
        'ego': '单 ego',
        'ego_glove': 'ego＋手套',
        'ego_finger': 'ego＋指套',
        'gloves': '手套',
        'gloves_ego': '手套＋ego',
      }[profile] ??
      profile;
  String get completionText => active
      ? '录制/保存中'
      : completion == 'complete'
      ? '完整结束'
      : completion == 'failed'
      ? '未完整结束'
      : '完整性未核验';
  String get durationText =>
      durationMs == null ? '时长未知' : formatRecordingDuration(durationMs);
  String get sizeText => formatRecordingSize(sizeBytes);
}

class RecordingsPage {
  RecordingsPage.fromJson(Map<String, dynamic> v, {int before = 0})
    : items = (v['items'] as List)
          .map(
            (e) => RecordingEntry.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      hasMore = v['has_more'] as bool,
      nextBefore = v['next_before'] as int? {
    if (v['version'] != 1 ||
        items.length > 10 ||
        hasMore && (items.isEmpty || nextBefore != items.last.index) ||
        !hasMore && nextBefore != null) {
      throw const FormatException('录制分页无效');
    }
    var previous = before == 0 ? 0x7fffffffffffffff : before;
    for (final e in items) {
      if (e.index >= previous) throw const FormatException('录制列表顺序无效');
      previous = e.index;
    }
  }
  final List<RecordingEntry> items;
  final bool hasMore;
  final int? nextBefore;
}
