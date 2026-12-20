import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../desktop_session.dart';
import '../format.dart';
import '../models.dart';
import '../store.dart';
import '../widgets/approval_card.dart';
import '../widgets/error_banner.dart';
import '../widgets/status_chip.dart';
import 'submit_task_page.dart';
import 'task_detail_page.dart';

class DesktopPage extends StatefulWidget {
  const DesktopPage({super.key, required this.profile, required this.repository});

  final DesktopProfile profile;
  final ProfileRepository repository;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

class _DesktopPageState extends State<DesktopPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late TabController _tabs;
  late DesktopProfile _profile;
  late DesktopSession _session;

  List<WorkerTask> _tasks = const <WorkerTask>[];
  List<RemoteApprovalEntry> _approvals = const <RemoteApprovalEntry>[];
  bool _loading = true;
  String? _error;
  int? _lastUpdated;
  String? _projectFilter;
  Future<void>? _inflight;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _profile = widget.profile;
    _session = DesktopSession(_profile);
    _tabs = TabController(length: 2, vsync: this)..addListener(_onTabChanged);
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _startTimer();
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!mounted) return;
      // 被其他页面（新建任务 / 任务详情 / 设置等）覆盖时暂停轮询，避免打字时被打断。
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      _refresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _startTimer();
    } else {
      // 后台不轮询：首版只做前台轮询（不做推送 / 后台保活）。
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _session.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _tabs.removeListener(_onTabChanged);
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _refresh() {
    final existing = _inflight;
    if (existing != null) return existing;
    final future = _doRefresh().whenComplete(() => _inflight = null);
    _inflight = future;
    return future;
  }

  Future<void> _doRefresh() async {
    try {
      final results = await Future.wait<dynamic>([
        _session.listProjects(),
        _session.listTasks(),
        _session.listApprovals(),
      ]);
      if (!mounted) return;
      final projects = results[0] as List<RemoteProjectSummary>;
      final tasks = results[1] as List<WorkerTask>;
      final approvals = results[2] as List<RemoteApprovalEntry>;
      final projectsChanged = _projectsSignature(projects) != _projectsSignature(_profile.projects);
      if (projectsChanged) {
        final updated = _profile.copyWith(projects: projects);
        await widget.repository.save(updated);
        _profile = updated;
        _session.dispose();
        _session = DesktopSession(updated);
      }
      if (_projectFilter != null && !projects.any((project) => project.id == _projectFilter)) {
        _projectFilter = null;
      }
      setState(() {
        _tasks = tasks;
        _approvals = approvals;
        _loading = false;
        _error = null;
        _lastUpdated = DateTime.now().millisecondsSinceEpoch;
      });
    } on RemoteApiException catch (error) {
      _setOffline(error.message);
    } on RemoteTransportException catch (error) {
      _setOffline(error.message);
    } catch (error) {
      _setOffline('$error');
    }
  }

  void _setOffline(String message) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = message;
    });
  }

  String _projectsSignature(List<RemoteProjectSummary> projects) =>
      projects.map((project) => '${project.id}:${project.name}').join('|');

  Future<void> _chooseEndpoint() async {
    final endpoints = _profile.endpoints;
    if (endpoints.length <= 1) return;
    final chosen = await showModalBottomSheet<BridgeEndpoint>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('选择连接线路'), dense: true),
            for (final endpoint in endpoints)
              ListTile(
                leading: Icon(
                  endpoint.url == _profile.selectedEndpointUrl
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(endpoint.kindLabel),
                subtitle: Text(endpoint.url, style: const TextStyle(fontSize: 12)),
                onTap: () => Navigator.of(ctx).pop(endpoint),
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(
                '首版手动选择线路，不会自动从局域网切到 Tailscale 或反向切换。',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || chosen.url == _profile.selectedEndpointUrl) return;
    final updated = _profile.copyWith(selectedEndpointUrl: chosen.url);
    await widget.repository.save(updated);
    if (!mounted) return;
    _session.dispose();
    setState(() {
      _profile = updated;
      _session = DesktopSession(updated);
      _error = null;
    });
    await _refresh();
  }

  Future<void> _decide(RemoteApprovalEntry entry, String decision) async {
    try {
      final result = await _session.decideApproval(interactionId: entry.id, decision: decision);
      if (!mounted) return;
      final message = result.accepted
          ? (decision == 'approve' ? '已在桌面批准：${entry.ruleTitle}' : '已在桌面拒绝：${entry.ruleTitle}')
          : result.reason == 'other_device'
              ? '该任务由其他设备提交，不能代为审批'
              : '审批项已失效或已由另一端处理，已刷新状态';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      await _refresh();
    }
  }

  Future<void> _openSubmit() async {
    final created = await Navigator.of(context).push<WorkerTask>(
      MaterialPageRoute(
        builder: (_) => SubmitTaskPage(session: _session, profile: _profile),
      ),
    );
    if (!mounted) return;
    // 即便在成功页点了「返回任务列表」，也刷新一次任务与待审批（桌面可能已经建好任务）。
    await _refresh();
    if (created != null && mounted) await _openTask(created.id);
  }

  Future<void> _openTask(String taskId) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TaskDetailPage(session: _session, profile: _profile, taskId: taskId),
      ),
    );
    if (mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_profile.label, overflow: TextOverflow.ellipsis),
            Text(
              '设备：${_profile.deviceName}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          IconButton(tooltip: '刷新', onPressed: _refresh, icon: const Icon(Icons.refresh)),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: [
            const Tab(text: '任务'),
            Tab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('待审批'),
                  if (_approvals.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 5),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: scheme.error,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${_approvals.length}',
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onError,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: _tabs.index == 0
          ? FloatingActionButton.extended(
              onPressed: _openSubmit,
              icon: const Icon(Icons.add),
              label: const Text('新建只读任务'),
            )
          : null,
      body: Column(
        children: [
          _statusBar(context),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _buildTasksTab(context),
                _buildApprovalsTab(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBar(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final endpoint = _profile.selectedEndpoint;
    final online = _error == null;
    final dark = theme.brightness == Brightness.dark;
    final onlineColor = dark ? const Color(0xFF7BD88F) : const Color(0xFF2E7D32);
    final color = online ? onlineColor : scheme.error;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      color: online ? scheme.surfaceContainerLow : scheme.errorContainer.withValues(alpha: 0.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(
                online ? '在线' : '离线',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  online
                      ? '桌面状态为准 · 上次同步 ${formatClock(_lastUpdated ?? 0)}'
                      : (_error ?? '无法连接桌面'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: online ? scheme.onSurfaceVariant : scheme.onErrorContainer,
                  ),
                ),
              ),
              if (!online)
                TextButton(
                  onPressed: _refresh,
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onErrorContainer,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('重试'),
                ),
            ],
          ),
          if (endpoint != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: InkWell(
                onTap: _profile.endpoints.length > 1 ? _chooseEndpoint : null,
                child: Row(
                  children: [
                    Icon(Icons.lan_outlined, size: 14, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '线路：${endpoint.kindLabel} · ${endpoint.url}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                    if (_profile.endpoints.length > 1)
                      Icon(Icons.expand_more, size: 16, color: scheme.onSurfaceVariant),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTasksTab(BuildContext context) {
    if (_loading && _tasks.isEmpty && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final filtered = _projectFilter == null
        ? _tasks
        : _tasks.where((task) => task.projectId == _projectFilter).toList(growable: false);
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 96),
        children: [
          if (_profile.projects.isNotEmpty) _projectFilterRow(context),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
              child: Column(
                children: [
                  Icon(Icons.task_alt, size: 48, color: Theme.of(context).colorScheme.outline),
                  const SizedBox(height: 10),
                  Text(
                    _projectFilter == null
                        ? '还没有任务'
                        : '这个项目还没有任务',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '点右下角「新建只读任务」可提交一个只读 Worker 任务；外部接管（MCP）提交的写任务也会出现在这里。',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          height: 1.4,
                        ),
                  ),
                ],
              ),
            )
          else
            for (final task in filtered) _taskCard(context, task),
        ],
      ),
    );
  }

  Widget _projectFilterRow(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: const Text('全部'),
                selected: _projectFilter == null,
                onSelected: (_) => setState(() => _projectFilter = null),
              ),
            ),
            for (final project in _profile.projects)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(project.name),
                  selected: _projectFilter == project.id,
                  onSelected: (_) => setState(() => _projectFilter = project.id),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _taskCard(BuildContext context, WorkerTask task) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusColor = taskStatusColor(context, task.status);
    final awaiting = task.awaitingApproval;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openTask(task.id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  StatusChip(label: task.statusLabel, color: statusColor),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      task.input.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, color: scheme.outline),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.folder_outlined, size: 14, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      _profile.projectName(task.projectId),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  Text(
                    task.input.mode == 'readonly' ? '只读' : '写任务',
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
                  ),
                ],
              ),
              if (task.status == 'waiting_approval')
                Container(
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.hourglass_top, size: 15, color: statusColor),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '待审批：${awaiting?.ruleTitle ?? awaiting?.tool ?? '需要桌面确认'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: statusColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (task.error != null && task.isTerminal)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    task.error!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '创建 ${formatDateTime(task.createdAt)}'
                  '${task.result != null ? ' · 用时 ${formatDuration(task.result!.durationSeconds)}' : ''}',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildApprovalsTab(BuildContext context) {
    if (_loading && _approvals.isEmpty && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        children: [
          const InfoBanner(
            message: '待审批项以桌面为准：普通风险单次确认可批；高危与越界写入需长按 1.5 秒再确认；策略禁止项没有批准入口。',
            icon: Icons.verified_user_outlined,
          ),
          if (_approvals.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
              child: Column(
                children: [
                  Icon(Icons.verified_outlined, size: 48, color: theme.colorScheme.outline),
                  const SizedBox(height: 10),
                  Text('当前没有待审批项', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 6),
                  Text(
                    'Worker 任务停在等待审批时，会出现在这里；也可以到任务详情里查看。',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            )
          else
            for (final entry in _approvals)
              ApprovalCard(
                key: ValueKey(entry.id),
                entry: entry,
                onDecide: (decision) => _decide(entry, decision),
              ),
        ],
      ),
    );
  }
}
