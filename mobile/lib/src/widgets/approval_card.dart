import 'dart:async';

import 'package:flutter/material.dart';

import '../format.dart';
import '../models.dart';
import 'status_chip.dart';

/// 单条待审批卡片：普通项单次确认，高危 / 越界写入需长按 1.5 秒再确认。
/// 是否可批由桌面返回的 canApprove/canReject 决定；denied 项没有任何操作入口。
class ApprovalCard extends StatefulWidget {
  const ApprovalCard({
    super.key,
    required this.entry,
    required this.onDecide,
    this.showTask = true,
  });

  final RemoteInteractionEntry entry;
  final Future<void> Function(String decision) onDecide;
  final bool showTask;

  @override
  State<ApprovalCard> createState() => _ApprovalCardState();
}

class _ApprovalCardState extends State<ApprovalCard> {
  bool _busy = false;
  double _holdProgress = 0;
  Timer? _holdTimer;

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  Future<void> _decide(String decision) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onDecide(decision);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndDecide(String decision) async {
    if (_busy) return;
    final entry = widget.entry;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(decision == 'approve' ? '确认批准该操作？' : '确认拒绝该操作？'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(child: _ApprovalDetail(entry: entry)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: decision == 'deny'
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                    foregroundColor: Theme.of(ctx).colorScheme.onError,
                  )
                : null,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(decision == 'approve' ? '批准执行' : '拒绝'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      if (mounted) setState(() => _holdProgress = 0);
      return;
    }
    await _decide(decision);
  }

  void _startHold() {
    if (_busy) return;
    _holdTimer?.cancel();
    const tickMs = 30;
    const totalTicks = 1500 ~/ tickMs;
    var ticks = 0;
    setState(() => _holdProgress = 0);
    _holdTimer = Timer.periodic(const Duration(milliseconds: tickMs), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      ticks += 1;
      final progress = ticks / totalTicks;
      if (progress >= 1) {
        timer.cancel();
        _holdTimer = null;
        setState(() => _holdProgress = 1);
        _confirmAndDecide('approve').whenComplete(() {
          if (mounted) setState(() => _holdProgress = 0);
        });
      } else {
        setState(() => _holdProgress = progress);
      }
    });
  }

  void _cancelHold() {
    if (_holdTimer == null) return;
    _holdTimer?.cancel();
    _holdTimer = null;
    if (mounted) setState(() => _holdProgress = 0);
  }

  String? _blockedReason(RemoteInteractionEntry entry) {
    if (entry.isDenied || entry.canApprove || entry.canReject) return null;
    return '该操作只能在电脑上处理。';
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final riskColor = approvalRiskColor(context, entry.risk);
    final blockedReason = _blockedReason(entry);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                StatusChip(label: entry.riskLabel, color: riskColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    entry.ruleTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (widget.showTask && (entry.taskTitle ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.assignment_outlined,
                      size: 14,
                      color: scheme.outline,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '任务：${entry.taskTitle}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 10),
            Text(entry.note, style: theme.textTheme.bodyMedium),
            if (entry.command != null && entry.command!.isNotEmpty)
              _CodeBlock(text: entry.command!),
            if (entry.cwd != null && entry.cwd!.isNotEmpty)
              _KeyValue(label: '工作目录', value: entry.cwd!),
            if (entry.targetPath != null && entry.targetPath!.isNotEmpty)
              _KeyValue(
                label: '目标路径',
                value: entry.targetPath!,
                emphasize: true,
              ),
            if (entry.preview.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final line in entry.preview)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('• ', style: theme.textTheme.bodySmall),
                            Expanded(
                              child: Text(
                                line,
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '桌面审批截止：${formatClock(entry.expiresAt)}${entry.expired ? '（已过期，刷新后消失）' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.outline,
                ),
              ),
            ),
            const Divider(height: 24),
            if (entry.isDenied)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.block, size: 16, color: scheme.error),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '桌面策略禁止该操作：没有批准或拒绝入口，任务会按策略自行失败/终止。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ),
                ],
              )
            else ...[
              if (entry.canApprove || entry.canReject)
                Row(
                  children: [
                    if (entry.canReject)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _confirmAndDecide('deny'),
                          icon: const Icon(Icons.block),
                          label: Text(_busy ? '提交中…' : '拒绝'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: scheme.error,
                            side: BorderSide(
                              color: scheme.error.withValues(alpha: 0.5),
                            ),
                          ),
                        ),
                      ),
                    if (entry.canApprove && entry.canReject)
                      const SizedBox(width: 10),
                    if (entry.canApprove)
                      Expanded(
                        child: entry.requiresLongPress
                            ? _HoldToApproveButton(
                                enabled: !_busy,
                                progress: _holdProgress,
                                onStart: _startHold,
                                onCancel: _cancelHold,
                              )
                            : FilledButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _confirmAndDecide('approve'),
                                icon: const Icon(Icons.check),
                                label: Text(_busy ? '提交中…' : '批准'),
                              ),
                      ),
                  ],
                ),
              if (blockedReason != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lock_outline, size: 16, color: scheme.outline),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          blockedReason,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: LinearProgressIndicator(),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HoldToApproveButton extends StatelessWidget {
  const _HoldToApproveButton({
    required this.enabled,
    required this.progress,
    required this.onStart,
    required this.onCancel,
  });

  final bool enabled;
  final double progress;
  final VoidCallback onStart;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = progress > 0
        ? '继续按住… ${(progress * 100).clamp(0, 100).round()}%'
        : '长按 1.5 秒批准';
    return Semantics(
      button: true,
      enabled: enabled,
      label: '长按 1.5 秒批准高危操作',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => onStart() : null,
        onTapUp: enabled ? (_) => onCancel() : null,
        onTapCancel: enabled ? onCancel : null,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: SizedBox(
            height: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  color: enabled
                      ? scheme.primary
                      : scheme.onSurface.withValues(alpha: 0.12),
                ),
                if (enabled && progress > 0)
                  Positioned.fill(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: progress.clamp(0.0, 1.0),
                        child: Container(
                          color: scheme.onPrimary.withValues(alpha: 0.25),
                        ),
                      ),
                    ),
                  ),
                Text(
                  label,
                  style: TextStyle(
                    color: enabled
                        ? scheme.onPrimary
                        : scheme.onSurface.withValues(alpha: 0.5),
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ApprovalDetail extends StatelessWidget {
  const _ApprovalDetail({required this.entry});

  final RemoteInteractionEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${entry.riskLabel} · ${entry.ruleTitle}',
          style: theme.textTheme.titleSmall,
        ),
        if (entry.targetPath != null && entry.targetPath!.isNotEmpty)
          _KeyValue(label: '目标路径', value: entry.targetPath!, emphasize: true),
        if (entry.command != null && entry.command!.isNotEmpty)
          _CodeBlock(text: entry.command!),
        if (entry.cwd != null && entry.cwd!.isNotEmpty)
          _KeyValue(label: '工作目录', value: entry.cwd!),
        if (entry.preview.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in entry.preview)
                  Text('• $line', style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(entry.note, style: theme.textTheme.bodySmall),
        ),
        if (entry.requiresLongPress)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '高危 / 越界写入：批准前请核对完整命令与路径。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: SelectableText(
        text,
        style: const TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          height: 1.4,
        ),
      ),
    );
  }
}

class _KeyValue extends StatelessWidget {
  const _KeyValue({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
          ),
          const SizedBox(height: 2),
          SelectableText(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              color: emphasize ? scheme.error : scheme.onSurface,
              fontWeight: emphasize ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }
}
