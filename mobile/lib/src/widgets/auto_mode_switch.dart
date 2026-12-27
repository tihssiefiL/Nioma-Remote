import 'package:flutter/material.dart';

/// 项目会话输入栏上的「全自动」开关。
///
/// 开启后本会话的审批、方案门禁与 Agent 提问全部自动通过；只取消「问人」，
/// 不扩大 WorkspaceGrant（未授权路径仍写不进去）。离线或切换中禁用并显示原因。
class AutoModeSwitch extends StatelessWidget {
  const AutoModeSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.lockedReason,
    this.compact = false,
  });

  /// true = 完全自动模式开启。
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
          value ? '全自动 · 免问' : '全自动',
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
