import 'package:flutter/material.dart';

import '../format.dart';
import '../models.dart';
import 'approval_card.dart';

/// 待处理交互的统一入口：按 `kind` 渲染审批卡、提问卡、方案确认卡或「请在电脑端确认」。
class InteractionCard extends StatelessWidget {
  const InteractionCard({
    super.key,
    required this.entry,
    required this.onRespond,
    this.showTask = true,
    this.onStop,
  });

  final RemoteInteractionEntry entry;
  final Future<void> Function(
    String decision, {
    List<List<String>>? answers,
    String? feedback,
  })
  onRespond;
  final bool showTask;

  /// 仅电脑可处理的事项（目录授权 / 系统安装审批）：只提供停止当前轮次。
  final Future<void> Function()? onStop;

  @override
  Widget build(BuildContext context) {
    if (entry.isHostConfirm) {
      return HostConfirmCard(
        key: ValueKey(entry.id),
        entry: entry,
        onStop: onStop,
      );
    }
    if (entry.isAskUser) {
      return AskUserCard(
        key: ValueKey(entry.id),
        entry: entry,
        onSubmit: (answers) => onRespond('', answers: answers),
      );
    }
    if (entry.isPlan) {
      return PlanCard(
        key: ValueKey(entry.id),
        entry: entry,
        onDecide: (decision, feedback) =>
            onRespond(decision, feedback: feedback),
      );
    }
    return ApprovalCard(
      key: ValueKey(entry.id),
      entry: entry,
      showTask: showTask,
      onDecide: (decision) => onRespond(decision),
    );
  }
}

/// 目录授权请求 / 系统软件安装与服务审批：只能在电脑端确认。
///
/// 手机不得复用普通命令的批准按钮：这里只展示状态与可用的停止操作。
class HostConfirmCard extends StatelessWidget {
  const HostConfirmCard({super.key, required this.entry, this.onStop});

  final RemoteInteractionEntry entry;
  final Future<void> Function()? onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.filled(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.computer_outlined,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    entry.title.isEmpty ? '需要电脑端确认' : entry.title,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '请在电脑端确认',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (onStop != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => onStop!(),
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('停止'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 电脑上 Agent 的提问：逐题选择选项或填写自定义回答。
class AskUserCard extends StatefulWidget {
  const AskUserCard({super.key, required this.entry, required this.onSubmit});

  final RemoteInteractionEntry entry;
  final Future<void> Function(List<List<String>> answers) onSubmit;

  @override
  State<AskUserCard> createState() => _AskUserCardState();
}

class _AskUserCardState extends State<AskUserCard> {
  final Map<String, List<String>> _selected = <String, List<String>>{};
  final Map<String, TextEditingController> _custom =
      <String, TextEditingController>{};
  bool _busy = false;

  @override
  void dispose() {
    for (final controller in _custom.values) {
      controller.dispose();
    }
    super.dispose();
  }

  TextEditingController _controller(String id) =>
      _custom.putIfAbsent(id, TextEditingController.new);

  List<String> _answerFor(AskUserQuestion question) {
    final row = [...(_selected[question.id] ?? const <String>[])];
    final extra = question.allowCustom
        ? _controller(question.id).text.trim()
        : '';
    if (extra.isNotEmpty && !row.contains(extra)) row.add(extra);
    return row;
  }

  void _toggle(AskUserQuestion question, String label) {
    if (_busy) return;
    setState(() {
      final row = _selected[question.id] ?? <String>[];
      final next = question.multiple
          ? (row.contains(label)
                ? row.where((item) => item != label).toList()
                : [...row, label])
          : (row.contains(label) ? <String>[] : [label]);
      _selected[question.id] = next;
    });
  }

  Future<void> _submit(List<List<String>> rows) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onSubmit(rows);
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

  Future<void> _submitAll() async {
    final rows = [
      for (final question in widget.entry.questions) _answerFor(question),
    ];
    if (!rows.any((row) => row.isNotEmpty)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('还没有回答任何一题')));
      return;
    }
    await _submit(rows);
  }

  Future<void> _skipAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('跳过这些提问？'),
        content: const Text('跳过等于一题都不答，模型不会替你假设。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('全部跳过'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _submit([for (final _ in widget.entry.questions) const <String>[]]);
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.help_outline, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '电脑端 Agent 想确认几件事',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if ((entry.taskTitle ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '任务：${entry.taskTitle}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            for (final question in entry.questions)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: question.multiple
                                ? scheme.tertiaryContainer
                                : scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            child: Text(
                              question.options.isEmpty
                                  ? '填写'
                                  : question.multiple
                                  ? '多选'
                                  : '单选',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: question.multiple
                                    ? scheme.onTertiaryContainer
                                    : scheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            question.header,
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(question.question, style: theme.textTheme.bodyMedium),
                    if (question.options.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (final option in question.options)
                              FilterChip(
                                showCheckmark: false,
                                avatar: Icon(
                                  question.multiple
                                      ? ((_selected[question.id] ?? const [])
                                                .contains(option.label)
                                            ? Icons.check_box
                                            : Icons.check_box_outline_blank)
                                      : ((_selected[question.id] ?? const [])
                                                .contains(option.label)
                                            ? Icons.radio_button_checked
                                            : Icons.radio_button_unchecked),
                                  size: 18,
                                ),
                                label: Text(option.label),
                                tooltip: option.description,
                                selected: (_selected[question.id] ?? const [])
                                    .contains(option.label),
                                onSelected: _busy
                                    ? null
                                    : (_) => _toggle(question, option.label),
                              ),
                          ],
                        ),
                      ),
                    if (question.allowCustom)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: TextField(
                          controller: _controller(question.id),
                          enabled: !_busy,
                          minLines: 1,
                          maxLines: 5,
                          keyboardType: TextInputType.multiline,
                          decoration: InputDecoration(
                            border: const OutlineInputBorder(),
                            isDense: true,
                            labelText: question.options.isEmpty
                                ? '输入你的回答'
                                : '自定义回答（可选）',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '桌面等待截止：${formatClock(entry.expiresAt)}${entry.expired ? '（已过期，刷新后消失）' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.outline,
                ),
              ),
            ),
            const Divider(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : _skipAll,
                    child: const Text('全部跳过'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _submitAll,
                    icon: const Icon(Icons.send),
                    label: Text(_busy ? '提交中…' : '提交回答'),
                  ),
                ),
              ],
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
    );
  }
}

/// 执行方案确认：看清要做什么、改哪里、怎么验收后再批准或调整。
class PlanCard extends StatefulWidget {
  const PlanCard({super.key, required this.entry, required this.onDecide});

  final RemoteInteractionEntry entry;
  final Future<void> Function(String decision, String? feedback) onDecide;

  @override
  State<PlanCard> createState() => _PlanCardState();
}

class _PlanCardState extends State<PlanCard> {
  final _feedback = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _feedback.dispose();
    super.dispose();
  }

  Future<void> _decide(String decision) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final feedback = _feedback.text.trim();
      await widget.onDecide(decision, feedback.isEmpty ? null : feedback);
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

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.checklist_rounded, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '先确认执行方案',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if ((entry.taskTitle ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '任务：${entry.taskTitle}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Text(entry.goal, style: theme.textTheme.bodyMedium),
            if (entry.steps.isNotEmpty)
              _PlanSection(title: '步骤', ordered: true, lines: entry.steps),
            if (entry.scope.isNotEmpty)
              _PlanSection(title: '涉及范围', lines: entry.scope),
            if (entry.verification.isNotEmpty)
              _PlanSection(title: '验收方式', lines: entry.verification),
            if (entry.risks.isNotEmpty)
              _PlanSection(title: '风险与回滚', lines: entry.risks),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '桌面等待截止：${formatClock(entry.expiresAt)}${entry.expired ? '（已过期，刷新后消失）' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.outline,
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _feedback,
              enabled: !_busy,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '调整意见（可选）',
              ),
            ),
            const Divider(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : () => _decide('reject'),
                    child: Text(_busy ? '提交中…' : '调整后重来'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _decide('approve'),
                    icon: const Icon(Icons.check),
                    label: const Text('批准执行'),
                  ),
                ),
              ],
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
    );
  }
}

class _PlanSection extends StatelessWidget {
  const _PlanSection({
    required this.title,
    required this.lines,
    this.ordered = false,
  });

  final String title;
  final List<String> lines;
  final bool ordered;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          for (var i = 0; i < lines.length; i += 1)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 20,
                    child: Text(
                      ordered ? '${i + 1}.' : '•',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  Expanded(
                    child: Text(lines[i], style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
