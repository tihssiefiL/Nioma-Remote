import 'package:flutter/material.dart';

/// 通用会话（Chat）输入栏上的「工具」开关。
///
/// 文案带「工具」二字；关闭后为纯对话，重新开启不恢复旧的临时授权。
/// 运行中、等待交互或离线时禁用，并显示原因。
class ToolsSwitch extends StatelessWidget {
  const ToolsSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.lockedReason,
    this.compact = false,
  });

  /// true = 工具开启（auto），false = 纯对话（off）。
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? lockedReason;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final disabled = onChanged == null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '工具',
          style:
              (compact ? theme.textTheme.labelMedium : theme.textTheme.bodyMedium)
                  ?.copyWith(
                    color: disabled
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.onSurface,
                  ),
        ),
        const SizedBox(width: 4),
        Switch(
          value: value,
          onChanged: disabled ? null : onChanged,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        if (lockedReason != null && lockedReason!.isNotEmpty)
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(
                lockedReason!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
