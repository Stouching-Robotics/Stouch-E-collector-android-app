// 数据页只读浏览；刷新和分页由用户触发，断开后保留列表并明确标为缓存。
import 'package:flutter/material.dart';
import '../app_localizations.dart';
import '../auxiliary/board_tools_controller.dart';

class RecordingsPanel extends StatelessWidget {
  const RecordingsPanel({super.key, required this.tools});
  final BoardToolsController tools;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TrText('录制数据', style: Theme.of(context).textTheme.titleLarge),
      SelectableText(
        tools.outputRoot.isEmpty
            ? AppStrings.of(context).text('保存目录未知')
            : tools.outputRoot,
      ),
      if (!tools.allowed) const TrText('当前为缓存列表；连接板端并空闲后可刷新'),
      if (!tools.supported) const TrText('当前板端尚未提供数据浏览扩展接口'),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton(
            key: const ValueKey('catalog_refresh'),
            onPressed: tools.canOperate ? () => tools.loadCatalog() : null,
            child: const TrText('刷新录制列表'),
          ),
          if (tools.busy)
            TextButton(onPressed: tools.cancel, child: const TrText('取消查询')),
        ],
      ),
      if (tools.refreshedAt != null)
        TrText('上次刷新：${tools.refreshedAt!.toLocal()}'),
      if (tools.busy) const LinearProgressIndicator(),
      if (tools.error != null)
        TrText(tools.error!, style: const TextStyle(color: Colors.red)),
      if (tools.entries.isEmpty)
        const Padding(
          padding: EdgeInsets.all(16),
          child: TrText('尚无录制列表，请点击刷新'),
        ),
      for (final item in tools.entries)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.directory,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                TrText(
                  '时长：${item.durationText} · 大小：${item.sizeText} · ${item.completionText}',
                ),
                if (item.profile.isNotEmpty) TrText('录制组合：${item.profileText}'),
                SelectableText(item.path),
              ],
            ),
          ),
        ),
      if (tools.hasMore)
        OutlinedButton(
          key: const ValueKey('catalog_more'),
          onPressed: tools.canOperate
              ? () => tools.loadCatalog(more: true)
              : null,
          child: const TrText('加载更多'),
        ),
    ],
  );
}
