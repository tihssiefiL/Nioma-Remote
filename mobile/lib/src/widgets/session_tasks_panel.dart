import 'package:flutter/material.dart';

import '../models.dart';

/// 当前会话的步骤计划进度（对应桌面输入框上方的 SessionTaskPanel）。
///
/// 紧凑显示完成数/总数与当前步骤，点击展开完整步骤列表；运行中只读，
/// 空闲时点击步骤可切换完成状态（由桌面校验并落盘）。
class SessionTasksPanel extends StatefulWidget {
  const SessionTasksPanel({
    super.key,
    required this.tasks,
    required this.running,
    this.onToggle,
  });

  final List<RemoteSessionTaskItem> tasks;
  final bool running;
  final Future<void> Function(RemoteSessionTaskItem task)? onToggle;

  @override
  State<SessionTasksPanel> createState() => _SessionTasksPanelState();
}

class _SessionTasksPanelState extends State<SessionTasksPanel> {
  bool _expanded = false;
  final Set<String> _toggling = <String>{};

  Future<void> _toggle(RemoteSessionTaskItem task) async {
    final onToggle = widget.onToggle;
    if (onToggle == null || widget.running || _toggling.contains(task.id)) {
      return;
    }
    setState(() => _toggling.add(task.id));
    try {
      await onToggle(task);
    } finally {
      if (mounted) setState(() => _toggling.remove(task.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final ordered = [...widget.tasks]
      ..sort((a, b) => a.order.compareTo(b.order));
    final total = ordered.length;
    if (total == 0) return const SizedBox.shrink();
    final completed = ordered.where((task) => task.isCompleted).length;
    // 全部完成即收起，与桌面一致：进度已完成时不再占用输入区高度。
    if (completed == total) return const SizedBox.shrink();
    final current = ordered.where((task) => task.isInProgress).firstOrNull;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final progressText = current == null
        ? '没有进行中的步骤'
        : '${widget.running ? '正在做' : '上次进行到'}：${current.text}';

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              expanded: _expanded,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
                  child: Row(
                    children: [
                      Icon(
                        Icons.checklist_rounded,
                        size: 18,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  '任务进度',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  '$completed/$total',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                value: completed / total,
                                minHeight: 4,
                                backgroundColor: scheme.surfaceContainerHighest,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              progressText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_expanded)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: Column(
                    children: [
                      for (final task in ordered) _taskRow(context, task),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _taskRow(BuildContext context, RemoteSessionTaskItem task) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final toggling = _toggling.contains(task.id);
    final canToggle = !widget.running && widget.onToggle != null && !toggling;
    final time = task.isCompleted
        ? '已完成'
        : task.isInProgress
        ? (widget.running ? '进行中' : '上次进行到')
        : task.isBlocked
        ? (task.blockReason == null ? '受阻' : '受阻：${task.blockReason}')
        : '待办';
    final (icon, color) = task.isCompleted
        ? (Icons.check_circle, scheme.primary)
        : task.isInProgress
        ? (Icons.timelapse, scheme.primary)
        : task.isBlocked
        ? (Icons.error_outline, scheme.error)
        : (Icons.radio_button_unchecked, scheme.onSurfaceVariant);

    return Semantics(
      button: canToggle,
      checked: task.isCompleted,
      label: '步骤：${task.text}',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: canToggle ? () => _toggle(task) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: Center(child: Icon(icon, size: 18, color: color)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: task.isCompleted
                            ? scheme.onSurfaceVariant
                            : scheme.onSurface,
                        decoration: task.isCompleted
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      time,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: task.isBlocked ? scheme.error : color,
                      ),
                    ),
                  ],
                ),
              ),
              if (toggling)
                const Padding(
                  padding: EdgeInsets.only(left: 8, top: 2),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
