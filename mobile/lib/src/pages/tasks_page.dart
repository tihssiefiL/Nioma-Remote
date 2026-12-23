import 'package:flutter/material.dart';

import '../desktop_session.dart';
import '../format.dart';
import '../models.dart';
import '../widgets/error_banner.dart';
import '../widgets/grouped_list.dart';
import '../widgets/status_chip.dart';
import 'task_detail_page.dart';

/// Worker 任务列表（对应桌面端 `tasks/list`）：入口在顶栏任务按钮。
class TasksPage extends StatefulWidget {
  const TasksPage({
    super.key,
    required this.session,
    required this.profile,
    this.initialTasks = const <WorkerTask>[],
    this.onChanged,
  });

  final DesktopSession session;
  final DesktopProfile profile;

  /// 主界面已加载的任务，先展示再后台刷新。
  final List<WorkerTask> initialTasks;
  final Future<void> Function()? onChanged;

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  late List<WorkerTask> _tasks;
  bool _loading = false;
  String? _error;
  String _filter = 'active';

  @override
  void initState() {
    super.initState();
    _tasks = widget.initialTasks;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tasks = await widget.session.listTasks(limit: 100);
      if (!mounted) return;
      setState(() {
        _tasks = tasks;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _openTask(WorkerTask task) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TaskDetailPage(
          session: widget.session,
          profile: widget.profile,
          taskId: task.id,
        ),
      ),
    );
    if (mounted) await _load();
    await widget.onChanged?.call();
  }

  String _relativeTime(int milliseconds) {
    if (milliseconds <= 0) return '';
    final diff = DateTime.now().millisecondsSinceEpoch - milliseconds;
    if (diff < 60 * 1000) return '刚刚';
    if (diff < 60 * 60 * 1000) return '${diff ~/ (60 * 1000)} 分钟前';
    if (diff < 24 * 60 * 60 * 1000) return '${diff ~/ (60 * 60 * 1000)} 小时前';
    return formatDateTime(milliseconds);
  }

  Widget _taskCard(BuildContext context, WorkerTask task) {
    final parts = <String>[
      widget.profile.projectName(task.projectId),
      if (task.input.mode == 'write')
        '可写模式'
      else if (task.input.mode == 'readonly')
        '只读模式',
    ];
    final time = _relativeTime(task.createdAt);
    if (time.isNotEmpty) parts.add(time);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      minVerticalPadding: 10,
      title: Text(
        task.input.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        parts.join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: StatusChip(
        label: task.statusLabel,
        color: taskStatusColor(context, task.status),
      ),
      onTap: () => _openTask(task),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = _tasks.where((task) => !task.isTerminal).toList();
    final done = _tasks.where((task) => task.isTerminal).toList();
    final list = _filter == 'active'
        ? active
        : _filter == 'done'
        ? done
        : _tasks;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('任务'),
            Text(
              widget.profile.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_loading) const LinearProgressIndicator(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: ErrorBanner(message: _error!, onRetry: _load),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                ChoiceChip(
                                  label: Text('进行中 · ${active.length}'),
                                  selected: _filter == 'active',
                                  onSelected: (_) =>
                                      setState(() => _filter = 'active'),
                                ),
                                ChoiceChip(
                                  label: Text('已结束 · ${done.length}'),
                                  selected: _filter == 'done',
                                  onSelected: (_) =>
                                      setState(() => _filter = 'done'),
                                ),
                                ChoiceChip(
                                  label: Text('全部 · ${_tasks.length}'),
                                  selected: _filter == 'all',
                                  onSelected: (_) =>
                                      setState(() => _filter = 'all'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (list.isEmpty)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                        sliver: SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 48),
                            child: Column(
                              children: [
                                Icon(
                                  Icons.assignment_outlined,
                                  size: 48,
                                  color: theme.colorScheme.outline,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  _filter == 'active' ? '暂无进行中的任务' : '暂无任务记录',
                                  style: theme.textTheme.titleSmall,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '这里显示电脑上提交的后台任务。',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                        sliver: GroupedList(
                          itemCount: list.length,
                          itemBuilder: (context, index) =>
                              _taskCard(context, list[index]),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
