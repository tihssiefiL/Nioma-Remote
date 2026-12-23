import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../attachments.dart';
import '../models.dart';

/// 输入框上方的待发送附件：缩略图、名称、大小、进度、移除与重试。
class ComposerAttachmentList extends StatelessWidget {
  const ComposerAttachmentList({
    super.key,
    required this.items,
    this.onRemove,
    this.onRetry,
  });

  final List<ComposerAttachment> items;
  final void Function(ComposerAttachment item)? onRemove;
  final void Function(ComposerAttachment item)? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: 78,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = items[index];
          return Container(
            width: 220,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
              border: item.isFailed
                  ? Border.all(color: theme.colorScheme.error)
                  : null,
            ),
            child: Row(
              children: [
                _thumb(item),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge,
                      ),
                      const SizedBox(height: 2),
                      if (item.isFailed)
                        Text(
                          item.error ?? '上传失败',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        )
                      else if (item.isUploading)
                        LinearProgressIndicator(
                          value: item.progress > 0 ? item.progress : null,
                          minHeight: 3,
                        )
                      else
                        Text(
                          '${item.sizeLabel} · 已上传',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (item.isFailed && onRetry != null)
                  IconButton(
                    tooltip: '重试上传',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.refresh, size: 18),
                    onPressed: () => onRetry!(item),
                  ),
                if (onRemove != null)
                  IconButton(
                    tooltip: '移除附件',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => onRemove!(item),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _thumb(ComposerAttachment item) {
    final bytes = item.bytes;
    if (item.isImage && bytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.memory(
          Uint8List.fromList(bytes),
          width: 42,
          height: 42,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _icon(Icons.image_outlined),
        ),
      );
    }
    return _icon(
      item.isImage ? Icons.image_outlined : Icons.insert_drive_file_outlined,
    );
  }

  Widget _icon(IconData icon) => Container(
    width: 42,
    height: 42,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: const Color(0x22000000),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Icon(icon, size: 22),
  );
}

/// 历史消息上的附件：只展示文件名、类型与大小（可点开查看原图）。
class HistoryAttachments extends StatelessWidget {
  const HistoryAttachments({super.key, required this.items});
  final List<RemoteAttachmentInfo> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final item in items)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    item.isImage
                        ? Icons.image_outlined
                        : Icons.insert_drive_file_outlined,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 200),
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${_typeLabel(item)} · ${formatBytes(item.size)}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _typeLabel(RemoteAttachmentInfo item) {
    final slash = item.mimeType.indexOf('/');
    if (slash < 0 || slash == item.mimeType.length - 1) {
      return item.isImage ? '图片' : '文件';
    }
    return item.mimeType.substring(slash + 1).toUpperCase();
  }
}
