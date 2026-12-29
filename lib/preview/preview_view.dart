// 两级单张预览：选择设备→选择相机→主动取图。切换菜单不访问硬件。
// RGB/触觉用请求到达板端时的最新JPEG，双目用请求后的短时取流，均不读取基线。
import 'package:flutter/material.dart';
import '../app_localizations.dart';
import '../auxiliary/board_tools_controller.dart';

class PreviewPanel extends StatefulWidget {
  const PreviewPanel({
    super.key,
    required this.tools,
    this.status = const {},
    this.allowedGroups = const ['gripper1', 'gripper2', 'ego'],
    this.selectedEgoLabel,
    this.compact = false,
  });
  final BoardToolsController tools;
  final Map<String, dynamic> status;
  // 采集页只展示当前录制大类中相关的设备，避免所有相机再次铺满界面。
  final List<String> allowedGroups;
  final String? selectedEgoLabel;
  final bool compact;

  static const groups = {
    'gripper1': '夹爪1',
    'gripper2': '夹爪2',
    'ego': 'ego',
    'hand_rgb1': 'hand_rgb1',
    'hand_rgb2': 'hand_rgb2',
  };
  static const cameras = {
    'yctc': '双目',
    'rgb': 'RGB',
    'tactile_left': '左触觉',
    'tactile_right': '右触觉',
  };
  static String targetLabel(String target) {
    final parts = target.split('.');
    return parts.length == 2
        ? '${groups[parts[0]] ?? parts[0]} ${cameras[parts[1]] ?? parts[1]}'
        : target;
  }

  @override
  State<PreviewPanel> createState() => _PreviewPanelState();
}

class _PreviewPanelState extends State<PreviewPanel> {
  late String group;
  late String camera;
  String get target => '$group.$camera';

  String get _initialGroup => widget.allowedGroups.contains('gripper1')
      ? 'gripper1'
      : widget.allowedGroups.first;

  @override
  void initState() {
    super.initState();
    group = _initialGroup;
    camera = group == 'ego' ? 'yctc' : 'rgb';
  }

  @override
  void didUpdateWidget(covariant PreviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.allowedGroups.contains(group) &&
        widget.allowedGroups.isNotEmpty) {
      group = _initialGroup;
      camera = group == 'ego' ? 'yctc' : 'rgb';
    }
  }

  String? get _activeEgoLabel {
    final explicit = widget.selectedEgoLabel?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final selectable = widget.status['selectable_devices'];
    if (selectable is! List) return null;
    final egos = selectable
        .whereType<Map>()
        .where((e) => e['t'] == 'ego_yctc')
        .toList();
    if (egos.length < 2) return null;
    final custom = widget.status['custom_selection'];
    if (custom is Map && custom['device_ids'] is List) {
      final ids = (custom['device_ids'] as List)
          .map((e) => e?.toString() ?? '')
          .where((e) => e.isNotEmpty)
          .toSet();
      for (final ego in egos) {
        final id = ego['id']?.toString() ?? '';
        final label = ego['l']?.toString().trim() ?? '';
        if (ids.contains(id) && label.isNotEmpty) return label;
      }
    }
    final firstLabel = egos.first['l']?.toString().trim() ?? '';
    return firstLabel.isEmpty ? null : firstLabel;
  }

  String _groupLabel(String g) {
    if (g == 'ego') {
      return _activeEgoLabel ?? PreviewPanel.groups[g] ?? g;
    }
    return PreviewPanel.groups[g] ?? g;
  }

  String _targetLabel(String t) {
    if (t == 'ego.yctc') {
      final active = _activeEgoLabel;
      if (active != null) return active;
    }
    return PreviewPanel.targetLabel(t);
  }

  // 只根据板端状态判断当前选中的组件。夹爪缺一个组件时，不能把所有相机都
  // 写成“待初始化”；离线、初始化和错误分别展示，不用旧预览推断设备在线。
  String? get unavailable {
    if (widget.tools.legacyPreview && target == 'ego.yctc') return null;
    if (camera == 'yctc' && widget.status['preview_version'] != 2) {
      return '当前板端尚未接入双目预览，请更新板端程序';
    }
    final components = widget.status['components'];
    final component = components is Map ? components['$group/$camera'] : null;
    final devices = widget.status['devices'];
    final role = devices is Map ? devices[group] : null;
    final state = component is Map ? component : role;
    if (state is! Map) {
      final selectable = widget.status['selectable_devices'];
      if (selectable is List &&
          selectable.any(
            (e) => e is Map && e['pg'] == group && e['r'] != false,
          )) {
        return null;
      }
      return '等待设备状态';
    }
    if (state['connected'] != true) return '该相机未连接';
    if (state['ready'] == true) return null;
    final error = state['error'] ?? state['reason'];
    if (error is String && error.isNotEmpty) return error;
    return state['state'] == 'initializing' ? '该相机正在初始化' : '该相机尚未就绪';
  }

  void select(String nextGroup, String nextCamera) {
    if (group == nextGroup && camera == nextCamera) return;
    // 取消会递增请求代次，防止切换前的迟到蓝牙结果重新覆盖新选择。
    widget.tools.cancel('已切换预览目标，请点击获取最新预览');
    setState(() {
      group = nextGroup;
      camera = nextCamera;
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.tools,
    builder: (context, _) => _panel(context),
  );

  Widget _panel(BuildContext context) {
    final tools = widget.tools;
    final reason = unavailable;
    final showingSelected =
        tools.preview != null && tools.previewImageTarget == target;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.compact) ...[
          const TrText(
            '空闲单张预览',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          const TrText('先选设备，再选相机，点击按钮才取图。RGB和触觉取当前最新帧，不使用基线图片。'),
          const SizedBox(height: 8),
        ],
        const TrText(
          '1. 选择设备',
          style: TextStyle(fontSize: 12.5, color: Color(0xFF6E7781)),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final e in PreviewPanel.groups.entries)
              if (widget.allowedGroups.contains(e.key))
                ChoiceChip(
                  key: ValueKey('preview_group_${e.key}'),
                  label: TrText(_groupLabel(e.key)),
                  selected: group == e.key,
                  onSelected: (_) =>
                      select(e.key, e.key == 'ego' ? 'yctc' : 'rgb'),
                ),
          ],
        ),
        const SizedBox(height: 8),
        const TrText('2. 选择相机'),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final e in PreviewPanel.cameras.entries)
              if (group == 'ego'
                  ? e.key == 'yctc'
                  : group.startsWith('hand_rgb')
                  ? e.key == 'rgb'
                  : true)
                ChoiceChip(
                  key: ValueKey('preview_camera_${e.key}'),
                  label: TrText(e.value),
                  selected: camera == e.key,
                  onSelected: (_) => select(group, e.key),
                ),
          ],
        ),
        if (reason != null)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: TrText(
              reason,
              key: const ValueKey('preview_unavailable'),
              style: const TextStyle(color: Color(0xFF9A6B2F), fontSize: 12.5),
            ),
          )
        else if (!tools.canPreview && !tools.busy)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: TrText(
              !tools.previewSupported ? '当前采集盒暂不支持预览' : '等待采集盒空闲状态后再取图',
              style: const TextStyle(color: Color(0xFF7B848E), fontSize: 12.5),
            ),
          ),
        const SizedBox(height: 8),
        SizedBox(
          height: 44,
          child: FilledButton.icon(
            key: const ValueKey('capture_preview'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF3E6B5C),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            onPressed: tools.canPreview && reason == null
                ? () => tools.capturePreview(target)
                : null,
            icon: const Icon(Icons.camera_alt_outlined, size: 18),
            label: TrText('获取最新预览 · ${_targetLabel(target)}'),
          ),
        ),
        if (tools.busy && tools.activity == '获取单张预览') ...[
          LinearProgressIndicator(
            value: tools.total > 0 ? tools.received / tools.total : null,
          ),
          TrText('${tools.received} / ${tools.total} 字节'),
          TextButton(onPressed: tools.cancel, child: const TrText('取消预览')),
        ],
        if (showingSelected) ...[
          TrText('上次取图：${_targetLabel(tools.previewImageTarget!)}'),
          if (tools.previewSourceAgeMs != null)
            TrText('板端取图时帧龄：${tools.previewSourceAgeMs} 毫秒'),
          if (tools.previewReceivedAt != null)
            TrText('手机接收时间：${tools.previewReceivedAt!.toLocal()}'),
          const TrText('这是上次成功取图，点击按钮才能更新；接收时间不是相机曝光时间。'),
          Image.memory(
            tools.preview!,
            gaplessPlayback: false,
            errorBuilder: (_, error, stack) => const TrText('预览JPEG无法显示'),
          ),
        ] else if (tools.preview != null)
          const TrText('已切换相机，请获取该相机的最新预览'),
        if (tools.error != null)
          TrText(tools.error!, style: const TextStyle(color: Colors.red)),
        if (tools.message != null) TrText(tools.message!),
      ],
    );
  }
}
