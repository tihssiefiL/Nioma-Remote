import 'package:flutter/material.dart';

import '../models.dart';

/// 模型选择器：按渠道分组列出可用模型；同名模型用渠道名区分，不可用模型禁用。
Future<RemoteModelOption?> showModelPicker(
  BuildContext context, {
  required List<RemoteModelOption> options,
  String? channelId,
  String? modelId,
}) {
  final channels = <String, List<RemoteModelOption>>{};
  for (final option in options) {
    channels.putIfAbsent(option.channelId, () => <RemoteModelOption>[]).add(option);
  }
  return showModalBottomSheet<RemoteModelOption>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  '选择模型',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final entry in channels.entries) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                  child: Text(
                    entry.value.first.channelLabel,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                for (final option in entry.value)
                  ListTile(
                    title: Text(option.label),
                    subtitle: option.available
                        ? null
                        : const Text('当前不可用'),
                    enabled: option.available,
                    selected:
                        option.channelId == channelId &&
                        option.modelId == modelId,
                    trailing:
                        option.channelId == channelId &&
                            option.modelId == modelId
                        ? const Icon(Icons.check)
                        : null,
                    onTap: option.available && option.modelId.isNotEmpty
                        ? () => Navigator.of(ctx).pop(option)
                        : null,
                  ),
              ],
              if (options.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('电脑端还没有可用的模型渠道。'),
                ),
            ],
          ),
        ),
      );
    },
  );
}
