import 'package:flutter/material.dart';
import 'app_localizations.dart';
import 'protocol.dart';

/// Compact customer-facing device states; technical measurements stay out.
class CameraStatusPanel extends StatelessWidget {
  const CameraStatusPanel({
    super.key,
    required this.status,
    required this.fresh,
    this.showGloves = true,
  });

  final BoardStatus status;
  final bool fresh;
  final bool showGloves;
  static const _green = Color(0xFF267552);
  static const _muted = Color(0xFF737A7E);
  static const _warning = Color(0xFF99621C);
  static const _cameras = {
    'ego/yctc': '主相机',
    'hand_rgb1/rgb': '腕部相机1',
    'hand_rgb2/rgb': '腕部相机2',
  };

  static bool supported(BoardStatus? status) {
    final components = status?.raw['components'];
    return components is Map &&
        (components.containsKey('hand_rgb1/rgb') ||
            components.containsKey('hand_rgb2/rgb'));
  }

  Map<String, dynamic> _component(String key) {
    final components = status.raw['components'];
    final value = components is Map ? components[key] : null;
    return value is Map ? Map<String, dynamic>.from(value) : const {};
  }

  String _label(Map<String, dynamic> value) {
    if (!fresh || status.deviceStatusUnavailable) return '待更新';
    if (value['connected'] == false) return '未连接';
    if (value['connected'] != true) return '待检测';
    return switch (value['state']) {
      'fault' || 'data_stale' || 'stale' => '异常',
      'starting' || 'waiting_data' || 'initializing' => '准备中',
      'streaming' || 'recording' => '录制中',
      'flushing' => '保存中',
      _ => value['ready'] == true ? '就绪' : '准备中',
    };
  }

  Widget _chip(String title, Map<String, dynamic> value, String key) {
    final label = _label(value);
    final color = const ['就绪', '录制中', '保存中'].contains(label)
        ? _green
        : const ['异常', '准备中'].contains(label)
        ? _warning
        : _muted;
    return Container(
      key: ValueKey(key),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: color.withAlpha(12),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: TrText(
              '$title · $label',
              maxLines: 2,
              style: TextStyle(color: color, fontSize: 12, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }

  Map<String, dynamic> _hand(String side) {
    final control = status.raw['control'];
    final gate = control is Map ? control['glove_init'] : null;
    final entry = gate is Map ? gate[side] : null;
    final fallback = status.gloves[side];
    final value = entry is Map
        ? entry
        : fallback is Map
        ? fallback
        : const {};
    return {
      'connected': value['present'] ?? value['connected'],
      'ready': value['ready'],
      'state': value['state'],
    };
  }

  @override
  Widget build(BuildContext context) => Column(
    key: const ValueKey('camera_status_panel'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const TrText('设备状态', style: TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final entry in _cameras.entries)
            _chip(
              entry.value,
              _component(entry.key),
              'camera_status_${entry.key.split('/').first}',
            ),
          if (showGloves) ...[
            _chip('左手套', _hand('left'), 'camera_status_glove_left'),
            _chip('右手套', _hand('right'), 'camera_status_glove_right'),
          ],
        ],
      ),
    ],
  );
}
