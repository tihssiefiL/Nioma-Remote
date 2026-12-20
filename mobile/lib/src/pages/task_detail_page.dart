import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../api_client.dart';
import '../desktop_session.dart';
import '../format.dart';
import '../models.dart';
import '../widgets/approval_card.dart';
import '../widgets/error_banner.dart';
import '../widgets/status_chip.dart';

class TaskDetailPage extends StatefulWidget {
  const TaskDetailPage({
    super.key,
    required this.session,
    required this.profile,
    required this.taskId,
  });

  final DesktopSession session;
  final DesktopProfile profile;
  final String taskId;

  @override
  State<TaskDetailPage> createState() => _TaskDetailPageState();
}

class _TaskDetailPageState extends State<TaskDetailPage> with WidgetsBindingObserver {
  WorkerTask? _task;
  List<RemoteApprovalEntry> _approvals = const <RemoteApprovalEntry>[];
  RemoteTaskProgress? _progress;
  final TextEditingController _messageController = TextEditingController();
  bool _loading = true;
  bool _inFlight = false;
  bool _cancelling = false;
  bool _sending = false;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      _load();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _load();
      _startTimer();
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _messageController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<RemoteTaskProgress?> _fetchProgress() async {
    try {
      return await widget.session.getTaskProgress(widget.taskId);
    } on RemoteApiException catch (error) {
      // 兼容尚未提供进度 RPC 的旧桌面主进程。
      if (error.code == 'REMOTE_METHOD_UNKNOWN') return null;
      rethrow;
    }
  }

  Future<void> _load() async {
    if (_inFlight) return;
    _inFlight = true;
    try {
      final results = await Future.wait<dynamic>([
        widget.session.getTask(widget.taskId),
        widget.session.listApprovals(taskId: widget.taskId),
        _fetchProgress(),
      ]);
      if (!mounted) return;
      final task = results[0] as WorkerTask;
      final approvals = results[1] as List<RemoteApprovalEntry>;
      final progress = results[2] as RemoteTaskProgress?;
      setState(() {
        _task = task;
        _approvals = approvals;
        _progress = progress;
        _loading = false;
        _error = null;
      });
      if (task.isTerminal) {
        _timer?.cancel();
        _timer = null;
      } else if (_timer == null) {
        _startTimer();
      }
    } on RemoteApiException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _loading = false;
        });
      }
    } on RemoteTransportException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _loading = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
          _loading = false;
        });
      }
    } finally {
      _inFlight = false;
    }
  }

  Future<void> _cancelTask() async {
    final task = _task;
    if (task == null || _cancelling) return;
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('取消任务？'),
        content: Text(
          '将向桌面发送取消请求：「${task.input.title}」。取消以桌面回执与状态为准；只能取消自己提交的任务，已产生的结果不会回滚。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('不取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认取消'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _cancelling = true);
    try {
      final updated = await widget.session.cancelTask(task.id);
      if (!mounted) return;
      setState(() {
        _task = updated;
        _cancelling = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('桌面已取消任务：${updated.statusLabel}')),
      );
    } on RemoteApiException catch (error) {
      if (!mounted) return;
      setState(() => _cancelling = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('取消失败：${error.message}')));
      await _load();
    } on RemoteTransportException catch (error) {
      if (!mounted) return;
      setState(() => _cancelling = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('取消失败：${error.message}')));
    } catch (error) {
      if (!mounted) return;
      setState(() => _cancelling = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('取消失败：$error')));
    }
  }

  Future<void> _decide(RemoteApprovalEntry entry, String decision) async {
    try {
      final result = await widget.session.decideApproval(interactionId: entry.id, decision: decision);
      if (!mounted) return;
      final message = result.accepted
          ? (decision == 'approve' ? '已在桌面批准：${entry.ruleTitle}' : '已在桌面拒绝：${entry.ruleTitle}')
          : result.reason == 'other_device'
              ? '该任务由其他设备提交，不能代为审批'
              : '审批项已失效或已由另一端处理，已刷新状态';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      await _load();
    }
  }

  Future<void> _sendMessage() async {
    final task = _task;
    final content = _messageController.text.trim();
    if (task == null || content.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final updated = await widget.session.sendMessage(task.id, content);
      if (!mounted) return;
      _messageController.clear();
      setState(() {
        _sending = false;
        _task = updated;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已发送，桌面会在同一会话里继续处理')),
      );
      if (!updated.isTerminal && _timer == null) _startTimer();
      await _load();
    } on RemoteApiException catch (error) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('发送失败：${error.message}')));
      await _load();
    } on RemoteTransportException catch (error) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('发送失败：${error.message}')));
    } catch (error) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('发送失败：$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('任务详情'),
        actions: [
          IconButton(tooltip: '刷新', onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 32),
          children: [
            if (_error != null) ErrorBanner(message: '连接桌面失败：$_error', onRetry: _load),
            if (_task == null)
              _loading
                  ? const Padding(
                      padding: EdgeInsets.only(top: 80),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : Padding(
                      padding: const EdgeInsets.only(top: 40),
                      child: Center(
                        child: OutlinedButton(onPressed: _load, child: const Text('重新加载任务')),
                      ),
                    )
            else
              ..._buildTaskSections(context, _task!),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildTaskSections(BuildContext context, WorkerTask task) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final result = task.result;
    return [
      Card(
        margin: const EdgeInsets.only(bottom: 10),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusChip(
                    label: task.statusLabel,
                    color: taskStatusColor(context, task.status),
                  ),
                  const SizedBox(width: 8),
                  Text('第 ${task.attempt} 次尝试', style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
                ],
              ),
              const SizedBox(height: 8),
              SelectableText(
                task.input.title,
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.folder_outlined, size: 15, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      widget.profile.projectName(task.projectId),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  Text(
                    task.input.mode == 'readonly' ? '只读' : '写任务',
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _metaRow(context, '任务号', task.id, mono: true),
              _metaRow(context, '创建', formatDateTime(task.createdAt)),
              if (task.startedAt != null) _metaRow(context, '开始', formatDateTime(task.startedAt!)),
              if (task.finishedAt != null) _metaRow(context, '结束', formatDateTime(task.finishedAt!)),
              if (task.status == 'waiting_approval')
                Container(
                  margin: const EdgeInsets.only(top: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: taskStatusColor(context, task.status).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.hourglass_top,
                        size: 17,
                        color: taskStatusColor(context, task.status),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          '任务停在等待审批：${task.awaitingApproval?.ruleTitle ?? task.awaitingApproval?.tool ?? '需要桌面确认'}。请在下方待审批项处理，或由电脑端 Nioma 裁决。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: taskStatusColor(context, task.status),
                            height: 1.4,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      if (_progress != null || !task.isTerminal) _liveSection(context, task),
      _section(
        context,
        '任务说明',
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              task.input.description.isEmpty ? '（未填写说明）' : task.input.description,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
            ),
            if (task.input.acceptanceCriteria.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('验收标准', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              for (final item in task.input.acceptanceCriteria)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('• ', style: theme.textTheme.bodyMedium),
                      Expanded(child: Text(item, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4))),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
      if (task.messages.isNotEmpty)
        _section(
          context,
          '消息记录（${task.messages.length}）',
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final message in [...task.messages].reversed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '第 ${message.attempt} 轮 · ${formatDateTime(message.at)}',
                        style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(
                        message.content,
                        style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      if (_approvals.isNotEmpty || task.status == 'waiting_approval') ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
          child: Row(
            children: [
              Text('待审批项', style: theme.textTheme.titleSmall),
              if (_approvals.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text('(${_approvals.length})', style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
              ],
            ],
          ),
        ),
        if (_approvals.isEmpty)
          const InfoBanner(
            message: '任务在等待审批，但这里暂时没有可远程处理的审批项：可能已由桌面处理、已过期，或正在刷新。',
            icon: Icons.hourglass_empty,
          )
        else
          for (final entry in _approvals)
            ApprovalCard(
              key: ValueKey('detail-${entry.id}'),
              entry: entry,
              showTask: false,
              onDecide: (decision) => _decide(entry, decision),
            ),
      ],
      if (result != null) _resultSection(context, result),
      if (task.error != null && task.error!.isNotEmpty)
        Card(
          margin: const EdgeInsets.only(bottom: 10),
          color: scheme.errorContainer.withValues(alpha: 0.5),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '结束原因',
                  style: theme.textTheme.titleSmall?.copyWith(color: scheme.onErrorContainer),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  task.error!,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer, height: 1.45),
                ),
              ],
            ),
          ),
        ),
      _followUpCard(context, task),
      if (!task.isTerminal)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: _cancelling ? null : _cancelTask,
                icon: _cancelling
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.cancel_outlined),
                label: Text(_cancelling ? '正在取消…' : '取消任务'),
              ),
              const SizedBox(height: 6),
              Text(
                '取消请求发出不等于已取消，以桌面回执与任务状态为准；只能取消自己提交的任务。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline, height: 1.4),
              ),
            ],
          ),
        )
      else
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            '任务已结束（${task.statusLabel}），不再轮询桌面。下拉可手动刷新。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
          ),
        ),
      const SizedBox(height: 10),
      Text(
        _timer == null ? '任务已结束' : '前台每 2 秒向桌面刷新一次状态',
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
      ),
    ];
  }

  Widget _liveSection(BuildContext context, WorkerTask task) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final progress = _progress;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    progress?.phaseLabel ??
                        (task.status == 'waiting_approval' ? '等待桌面审批…' : '正在同步桌面进度…'),
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (progress != null)
                  Text(
                    formatClock(progress.updatedAt),
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
                  ),
              ],
            ),
            if (progress != null) ...[
              const SizedBox(height: 6),
              Text(
                '任务状态：${task.statusLabel}',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (progress.steps.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('最近工具步骤', style: theme.textTheme.labelMedium?.copyWith(color: scheme.outline)),
                const SizedBox(height: 4),
                for (final step in progress.steps)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(
                      children: [
                        Icon(
                          step.status == 'running'
                              ? Icons.autorenew
                              : step.status == 'ok'
                                  ? Icons.check_circle_outline
                                  : Icons.error_outline,
                          size: 15,
                          color: step.status == 'running'
                              ? scheme.primary
                              : step.status == 'ok'
                                  ? scheme.onSurfaceVariant
                                  : scheme.error,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            step.name,
                            style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                          ),
                        ),
                        Text(
                          step.status == 'running' ? '执行中' : step.status == 'ok' ? '完成' : '失败',
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
                        ),
                      ],
                    ),
                  ),
              ],
              if (progress.thinking != null) ...[
                const SizedBox(height: 10),
                Text('思考过程', style: theme.textTheme.labelMedium?.copyWith(color: scheme.outline)),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      progress.thinking!,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.45),
                    ),
                  ),
                ),
              ],
              if (progress.text.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('正在输出', style: theme.textTheme.labelMedium?.copyWith(color: scheme.outline)),
                const SizedBox(height: 4),
                SelectableText(
                  progress.text,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _followUpCard(BuildContext context, WorkerTask task) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final canSubmit = widget.profile.permissions.contains('submit');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.forum_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Text(
                  task.isTerminal ? '继续对话' : '追加消息',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              task.isTerminal
                  ? '任务已结束；发送后会在同一会话里开启新一轮（第 ${task.attempt + 1} 次尝试）。'
                  : '任务仍在进行；消息会追加到下一轮尝试。',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _messageController,
              minLines: 2,
              maxLines: 4,
              enabled: canSubmit && !_sending,
              decoration: const InputDecoration(
                hintText: '输入要追加的消息…',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: canSubmit && !_sending ? _sendMessage : null,
                icon: _sending
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send_outlined),
                label: Text(_sending ? '发送中…' : '发送'),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              canSubmit
                  ? '只能对自己提交的任务追加消息；只读任务仍不能写入，写任务仍按桌面审批策略处理。'
                  : '当前设备没有「提交只读任务」权限，不能追加消息。',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline, height: 1.35),
            ),
          ],
        ),
      ),
    );
  }

  MarkdownStyleSheet _markdownStyle(ThemeData theme) {
    final scheme = theme.colorScheme;
    return MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
      h1: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
      h2: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
      h3: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
      code: TextStyle(
        fontFamily: 'monospace',
        fontSize: 12.5,
        backgroundColor: scheme.surfaceContainerHighest,
      ),
      codeblockPadding: const EdgeInsets.all(10),
      codeblockDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      blockquoteDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      listBullet: theme.textTheme.bodyMedium,
    );
  }

  Widget _section(BuildContext context, String title, Widget child) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }

  Widget _metaRow(BuildContext context, String label, String value, {bool mono = false}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 52,
            child: Text(label, style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline)),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontFamily: mono ? 'monospace' : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultSection(BuildContext context, WorkerTaskResult result) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final okColor = dark ? const Color(0xFF7BD88F) : const Color(0xFF2E7D32);
    final durationLine = '用时 ${formatDuration(result.durationSeconds)}'
        '${result.inputTokens != null || result.outputTokens != null ? ' · tokens 输入 ${result.inputTokens ?? '-'} / 输出 ${result.outputTokens ?? '-'}' : ''}';
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.assignment_turned_in_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Text('桌面结果', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 8),
            if (result.summary.isEmpty)
              SelectableText(
                '（桌面未返回摘要）',
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
              )
            else
              MarkdownBody(
                data: result.summary,
                selectable: true,
                styleSheet: _markdownStyle(theme),
              ),
            const SizedBox(height: 10),
            Text('改动文件（${result.changedFiles.length}）', style: theme.textTheme.labelMedium?.copyWith(color: scheme.outline)),
            const SizedBox(height: 4),
            if (result.changedFiles.isEmpty)
              Text('没有改动文件', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
            else
              for (final path in result.changedFiles)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.insert_drive_file_outlined, size: 14, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          path,
                          style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                        ),
                      ),
                    ],
                  ),
                ),
            const SizedBox(height: 10),
            Text('验证结果', style: theme.textTheme.labelMedium?.copyWith(color: scheme.outline)),
            const SizedBox(height: 4),
            if (result.verification.isEmpty)
              Text('没有验证记录', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
            else
              for (final check in result.verification)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        check.status == 'passed'
                            ? Icons.check_circle
                            : check.status == 'failed'
                                ? Icons.cancel
                                : Icons.help_outline,
                        size: 16,
                        color: check.status == 'passed'
                            ? okColor
                            : check.status == 'failed'
                                ? scheme.error
                                : scheme.outline,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${check.name} · ${check.status == 'passed' ? '通过' : check.status == 'failed' ? '失败' : '未知'}',
                              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            if (check.detail != null && check.detail!.isNotEmpty)
                              Text(
                                check.detail!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontFamily: 'monospace',
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            const SizedBox(height: 10),
            Text(durationLine, style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
          ],
        ),
      ),
    );
  }
}
