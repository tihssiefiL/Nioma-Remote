import 'package:flutter/material.dart';

import '../attachments.dart';
import 'attachment_chips.dart';

class ChatComposer extends StatelessWidget {
  const ChatComposer({
    super.key,
    required this.controller,
    required this.busy,
    required this.onSend,
    this.attachmentsEnabled = false,
    this.attachments = const <ComposerAttachment>[],
    this.onAttach,
    this.onRemoveAttachment,
    this.onRetryAttachment,
    this.hintText = '给 Nioma 发消息',
    this.blockedReason,
    this.focusNode,
  });

  final TextEditingController controller;
  final bool busy;
  final VoidCallback? onSend;

  /// 电脑端声明 `attachments` 能力时才显示附件入口。
  final bool attachmentsEnabled;
  final List<ComposerAttachment> attachments;
  final void Function(AttachmentSourceKind source)? onAttach;
  final void Function(ComposerAttachment item)? onRemoveAttachment;
  final void Function(ComposerAttachment item)? onRetryAttachment;
  final String hintText;

  /// 不能发送时的原因（例如有失败附件需要移除或重试）。
  final String? blockedReason;
  final FocusNode? focusNode;

  Future<void> _pickSource(BuildContext context) async {
    final source = await showModalBottomSheet<AttachmentSourceKind>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('拍照'),
              onTap: () => Navigator.pop(ctx, AttachmentSourceKind.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('从相册选择'),
              onTap: () => Navigator.pop(ctx, AttachmentSourceKind.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('选择文件'),
              onTap: () => Navigator.pop(ctx, AttachmentSourceKind.file),
            ),
          ],
        ),
      ),
    );
    if (source != null) onAttach?.call(source);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (attachments.isNotEmpty)
          ComposerAttachmentList(
            items: attachments,
            onRemove: onRemoveAttachment,
            onRetry: onRetryAttachment,
          ),
        if (blockedReason != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              blockedReason!,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(26),
          ),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (attachmentsEnabled)
                  IconButton(
                    tooltip: '添加图片或文件',
                    onPressed: busy ? null : () => _pickSource(context),
                    icon: const Icon(Icons.attach_file_rounded),
                  ),
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    readOnly: busy,
                    minLines: 1,
                    maxLines: 5,
                    decoration:
                        InputDecoration.collapsed(hintText: hintText).copyWith(
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 14,
                            horizontal: 10,
                          ),
                          filled: false,
                        ),
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: controller,
                  builder: (context, value, _) => IconButton.filled(
                    tooltip: '发送',
                    onPressed: busy || value.text.trim().isEmpty ? null : onSend,
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
