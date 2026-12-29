// 文件职责（阅读导航）
// 提供低饱和度极简多板切换条与紧凑单列设备勾选清单（含可展开的“同步设置”）。
// 链路：界面 → controller / MultiBoardManager → BLE传输/协议 → 板端控制器。

import 'package:flutter/material.dart';
import '../app_localizations.dart';
import '../controller.dart';
import '../multi_board_manager.dart';

const _ink = Color(0xFF2C333A);
const _muted = Color(0xFF7B848E);
const _border = Color(0xFFEAECEF);
const _hairline = Color(0xFFF0F2F5);
// 克制低饱和度莫兰迪灰绿与暗珊红，耐看不刺眼
const _sage = Color(0xFF3E6B5C);
const _sageSoft = Color(0xFFEEF4F1);
const _sageBorder = Color(0xFFC2D4CC);
const _coral = Color(0xFFB85450);
const _coralSoft = Color(0xFFFBF0EF);
const _amber = Color(0xFF9E7037);
const _amberSoft = Color(0xFFFBF5EC);
const _cardShadow = [
  BoxShadow(color: Color(0x06000000), blurRadius: 10, offset: Offset(0, 2)),
];

/// 顶部多板快速切换条：柔和低饱和度胶囊 + 紧凑圆形加号按钮。
class BoardSwitcherBar extends StatelessWidget {
  const BoardSwitcherBar({
    super.key,
    required this.manager,
    required this.onAddBoard,
  });

  final MultiBoardManager manager;
  final VoidCallback onAddBoard;

  @override
  Widget build(BuildContext context) {
    final boards = manager.boards;
    if (boards.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              key: const ValueKey('board_switcher_bar'),
              scrollDirection: Axis.horizontal,
              itemCount: boards.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final slot = boards[index];
                final active = slot.id == manager.activeBoardId;
                final recording = slot.isRecording;
                final dotColor = !slot.controller.connected
                    ? _amber
                    : recording
                    ? _coral
                    : const Color(0xFF558B73);
                return Material(
                  color: active ? _sageSoft : Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(
                      color: active ? _sageBorder : _border,
                      width: 1,
                    ),
                  ),
                  child: InkWell(
                    key: ValueKey('switch_board_${slot.id}'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => manager.selectBoard(slot.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6.5,
                            height: 6.5,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: dotColor,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Text(
                            slot.displayName,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: active
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: active ? _sage : _ink,
                            ),
                          ),
                          if (recording) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5.5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: _coralSoft,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                slot.controller.recordingDuration,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                  color: _coral,
                                ),
                              ),
                            ),
                          ] else if (!slot.controller.connected) ...[
                            const SizedBox(width: 5),
                            TrText(
                              slot.shortStatus,
                              style: const TextStyle(
                                fontSize: 11,
                                color: _muted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: _border),
            ),
            child: InkWell(
              key: const ValueKey('board_switcher_add'),
              borderRadius: BorderRadius.circular(10),
              onTap: onAddBoard,
              child: const SizedBox(
                width: 36,
                height: 36,
                child: Icon(Icons.add, size: 18, color: _muted),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 极简单列设备勾选清单卡片：低饱和度配色，一行一个设备，底部可展开“同步设置”。
class FreeDeviceSelectorCard extends StatelessWidget {
  const FreeDeviceSelectorCard({
    super.key,
    required this.controller,
    required this.locked,
    this.showSerials = false,
  });

  final MonitorController controller;
  final bool locked;
  final bool showSerials;

  static IconData _iconForType(String type) => switch (type) {
    'ego_yctc' => Icons.videocam_outlined,
    'glove' => Icons.back_hand_outlined,
    'fingertip' => Icons.touch_app_outlined,
    'decxin' => Icons.camera_alt_outlined,
    'umi' => Icons.precision_manufacturing_outlined,
    _ => Icons.usb_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final devices = controller.selectableDevices;
    final validation = controller.customSelectionValidation;
    final allSelected =
        devices.isNotEmpty && validation.selectedCount == devices.length;
    final hasUmi = devices.any(
      (d) => d.type == 'umi' && controller.isDeviceSelected(d.id),
    );

    return Container(
      key: const ValueKey('free_device_selector_card'),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
        boxShadow: _cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.white,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 13, 16, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const TrText(
                    '采集设备',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: _ink,
                    ),
                  ),
                  if (devices.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: validation.valid ? _sageSoft : _amberSoft,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: TrText(
                        '${validation.selectedCount}/${devices.length}',
                        key: const ValueKey('selected_device_count'),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: validation.valid ? _sage : _amber,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (devices.isNotEmpty)
                    TextButton(
                      key: const ValueKey('toggle_select_all_devices'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 28),
                        foregroundColor: _sage,
                      ),
                      onPressed: locked
                          ? null
                          : () => controller.selectAllSelectableDevices(
                              !allSelected,
                            ),
                      child: TrText(
                        allSelected ? '清空' : '全选',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              if (devices.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 18),
                  child: TrText(
                    '未识别到传感器，请检查 USB 连接',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _muted, fontSize: 13),
                  ),
                )
              else
                Column(
                  children: [
                    for (var i = 0; i < devices.length; i++) ...[
                      if (i > 0) const Divider(height: 1, color: _hairline),
                      _deviceRow(devices[i]),
                    ],
                  ],
                ),
              if (devices.isNotEmpty &&
                  !validation.valid &&
                  validation.error != null)
                Container(
                  key: const ValueKey('custom_selection_error'),
                  margin: const EdgeInsets.only(top: 6, bottom: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: _coralSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 15,
                        color: _coral,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: TrText(
                          validation.error!,
                          style: const TextStyle(fontSize: 12, color: _coral),
                        ),
                      ),
                    ],
                  ),
                ),
              if (devices.isNotEmpty &&
                  validation.valid &&
                  validation.legacyWarnings.isNotEmpty)
                Container(
                  key: const ValueKey('custom_selection_legacy_notice'),
                  margin: const EdgeInsets.only(top: 6, bottom: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: _amberSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 1),
                        child: Icon(
                          Icons.info_outline,
                          size: 15,
                          color: _amber,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: TrText(
                          validation.legacyWarnings.join('\n'),
                          style: const TextStyle(fontSize: 12, color: _amber),
                        ),
                      ),
                    ],
                  ),
                ),
              if (devices.isNotEmpty &&
                  (validation.selectedCount >= 2 || hasUmi)) ...[
                const Divider(height: 1, color: _hairline),
                Theme(
                  data: Theme.of(
                    context,
                  ).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    key: const ValueKey('advanced_capture_params'),
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Row(
                      children: [
                        const Icon(Icons.sync_rounded, size: 15, color: _muted),
                        const SizedBox(width: 7),
                        const TrText(
                          '同步设置',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: _muted,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TrText(
                            '${validation.syncSource != null ? syncSourceDisplayName(validation.syncSource!) : '无同步源'} · ${controller.customSyncMode.label}',
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 12,
                              color: _muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    children: [
                      _paramRow(
                        title: '同步源（唯一）',
                        children: validation.syncSourceOptions.isEmpty
                            ? [
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 4),
                                  child: TrText(
                                    '无（独立采集）',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: _muted,
                                    ),
                                  ),
                                ),
                              ]
                            : [
                                for (final cand in validation.syncSourceOptions)
                                  ChoiceChip(
                                    key: ValueKey('source_device_${cand.id}'),
                                    visualDensity: VisualDensity.compact,
                                    showCheckmark: false,
                                    side: BorderSide(
                                      color:
                                          validation.syncSource?.id == cand.id
                                          ? _sageBorder
                                          : _border,
                                    ),
                                    backgroundColor: Colors.white,
                                    selectedColor: _sageSoft,
                                    label: TrText(
                                      syncSourceDisplayName(cand),
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight:
                                            validation.syncSource?.id == cand.id
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        color:
                                            validation.syncSource?.id == cand.id
                                            ? _sage
                                            : _ink,
                                      ),
                                    ),
                                    selected:
                                        validation.syncSource?.id == cand.id,
                                    onSelected: locked
                                        ? null
                                        : (v) {
                                            if (v) {
                                              controller
                                                  .setCustomSourceDeviceId(
                                                    cand.id,
                                                  );
                                            }
                                          },
                                  ),
                              ],
                      ),
                      const SizedBox(height: 8),
                      _paramRow(
                        title: '同步模式',
                        children: [
                          for (final mode in CustomSyncMode.values)
                            ChoiceChip(
                              key: ValueKey('sync_mode_${mode.name}'),
                              visualDensity: VisualDensity.compact,
                              showCheckmark: false,
                              side: BorderSide(
                                color: controller.customSyncMode == mode
                                    ? _sageBorder
                                    : _border,
                              ),
                              backgroundColor: Colors.white,
                              selectedColor: _sageSoft,
                              label: TrText(
                                mode.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: controller.customSyncMode == mode
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: controller.customSyncMode == mode
                                      ? _sage
                                      : _ink,
                                ),
                              ),
                              selected: controller.customSyncMode == mode,
                              onSelected: locked
                                  ? null
                                  : (v) {
                                      if (v) controller.setCustomSyncMode(mode);
                                    },
                            ),
                        ],
                      ),
                      if (validation.syncHint != null) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TrText(
                            validation.syncHint!,
                            style: const TextStyle(fontSize: 11.5, color: _muted),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _deviceRow(SelectableDevice device) {
    final checked = controller.isDeviceSelected(device.id);
    final isBad = device.isUnsupported;
    final isLegacy = device.isLegacy;
    final badgeBg = isBad
        ? _coralSoft
        : isLegacy
        ? _amberSoft
        : const Color(0xFFF3F5F7);
    final badgeFg = isBad
        ? _coral
        : isLegacy
        ? _amber
        : _muted;
    final statusBadge = isBad
        ? '不支持'
        : isLegacy
        ? '建议升级'
        : '';
    return InkWell(
      key: ValueKey('select_device_${device.id}'),
      borderRadius: BorderRadius.circular(10),
      onTap: locked ? null : () => controller.toggleSelectableDevice(device.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: isBad
                    ? _coralSoft
                    : checked
                    ? _sageSoft
                    : const Color(0xFFF4F6F8),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                _iconForType(device.type),
                size: 17,
                color: isBad
                    ? _coral
                    : checked
                    ? _sage
                    : _muted,
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 2,
                    children: [
                      TrText(
                        device.label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: checked ? FontWeight.w600 : FontWeight.w500,
                          color: isBad
                              ? _coral
                              : checked
                              ? _ink
                              : _muted,
                        ),
                      ),
                      if (device.firmware.isNotEmpty)
                        Container(
                          key: ValueKey('device_fw_${device.id}'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: badgeBg,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: TrText(
                            statusBadge.isEmpty
                                ? '固件 ${device.firmware}'
                                : '固件 ${device.firmware} · $statusBadge',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: isBad || isLegacy
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: badgeFg,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (isBad || isLegacy) ...[
                    const SizedBox(height: 2),
                    TrText(
                      device.compatReason.isNotEmpty
                          ? device.compatReason
                          : (isBad ? '固件版本不支持，禁止录制' : '固件偏旧，建议升级'),
                      style: TextStyle(
                        fontSize: 11,
                        color: isBad ? _coral : _amber,
                      ),
                    ),
                  ],
                  if (device.supportedVersions.isNotEmpty &&
                      (isBad || isLegacy || showSerials)) ...[
                    const SizedBox(height: 1),
                    TrText(
                      '支持版本：${device.supportedVersions}',
                      style: const TextStyle(fontSize: 10.5, color: _muted),
                    ),
                  ],
                  if (showSerials && device.serial.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      device.serial,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: _muted),
                    ),
                  ],
                ],
              ),
            ),
            AnimatedContainer(
              key: ValueKey('switch_device_${device.id}'),
              duration: const Duration(milliseconds: 140),
              width: 21,
              height: 21,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: checked ? (isBad ? _coral : _sage) : Colors.transparent,
                border: Border.all(
                  color: checked
                      ? (isBad ? _coral : _sage)
                      : const Color(0xFFCFD6DD),
                  width: 1.5,
                ),
              ),
              child: checked
                  ? const Icon(Icons.check, size: 13.5, color: Colors.white)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _paramRow({
    required String title,
    required List<Widget> children,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      TrText(
        title,
        style: const TextStyle(
          fontSize: 11.5,
          color: _muted,
          fontWeight: FontWeight.w500,
        ),
      ),
      const SizedBox(height: 6),
      Wrap(spacing: 8, runSpacing: 6, children: children),
    ],
  );
}
