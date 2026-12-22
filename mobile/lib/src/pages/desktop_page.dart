import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../notifications.dart';
import '../conversation.dart';
import 'conversation_page.dart';
import '../desktop_session.dart';

import '../models.dart';
import '../store.dart';
import '../iroh_net.dart';
import '../widgets/interaction_cards.dart';
import '../widgets/error_banner.dart';

import 'new_conversation_page.dart';
import 'task_detail_page.dart';

class DesktopPage extends StatefulWidget {
  const DesktopPage({
    super.key,
    required this.profile,
    required this.onSettings,
    required this.repository,
  });

  final VoidCallback onSettings;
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

  ConversationList _chats = const ConversationList();
  List<WorkerTask> _tasks = const <WorkerTask>[];
  List<RemoteInteractionEntry> _interactions = const <RemoteInteractionEntry>[];
  bool _loading = true;
  String? _error;

  String? _projectFilter;
  Future<void>? _inflight;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _profile = widget.profile;
    _session = DesktopSession(_profile);
    _tabs = TabController(length: 3, vsync: this)..addListener(_onTabChanged);
    WidgetsBinding.instance.addObserver(this);
    tappedNotification.addListener(_onTap);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onTap());
    _refresh();
    _startTimer();
  }

  void _onTap() {
    if (!mounted) return;
    final raw = tappedNotification.value;
    if (raw == null) return;
    tappedNotification.value = null;
    final target = (jsonDecode(raw) as List).cast<String>();
    if (target.first != _profile.id) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请在设置中切换到收到通知的电脑')));
      return;
    }
    if (target[1] == 'session') {
      _openConversation(target.last);
    } else {
      _openTask(target.last);
    }
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!mounted) return;
      _refresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _startTimer();
    } else {
      // 后台检查交给系统调度。
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    tappedNotification.removeListener(_onTap);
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
        _session.listTasks(limit: 100),
        _session.listInteractions(),
        _session.conversations(),
        _session.getProfileNames(),
      ]);
      if (!mounted) return;
      final projects = results[0] as List<RemoteProjectSummary>;
      final tasks = results[1] as List<WorkerTask>;
      final interactions = results[2] as List<RemoteInteractionEntry>;
      final chats = results[3] as ConversationList;
      final names = results[4] as RemoteProfileNames?;
      unawaited(
        notifyUpdates(
          widget.repository.store,
          _profile.id,
          tasks,
          interactions,
          chats,
          foreground: true, // 前台列表已实时刷新，不弹系统通知
        ).catchError((Object e) {
          debugPrint('通知检查失败：$e');
        }),
      );
      final projectsChanged =
          _projectsSignature(projects) != _projectsSignature(_profile.projects);
      var nextProfile = _profile;
      var profileDirty = false;
      final latestRoutes = _session.profile;
      if (!identical(nextProfile.endpoints, latestRoutes.endpoints) ||
          nextProfile.selectedEndpointId != latestRoutes.selectedEndpointId) {
        nextProfile = nextProfile.copyWith(
          endpoints: latestRoutes.endpoints,
          selectedEndpointId: latestRoutes.selectedEndpointId,
        );
        profileDirty = true;
      }
      if (projectsChanged) {
        nextProfile = nextProfile.copyWith(projects: projects);
        profileDirty = true;
      }
      if (names != null &&
          (names.desktopName != nextProfile.label ||
              names.deviceName != nextProfile.deviceName)) {
        nextProfile = nextProfile.copyWith(
          label: names.desktopName,
          deviceName: names.deviceName,
        );
        profileDirty = true;
      }
      if (profileDirty) {
        _profile = nextProfile;
        unawaited(
          widget.repository.save(nextProfile).catchError((Object e) {
            debugPrint('保存档案失败：$e');
          }),
        );
      }
      if (_projectFilter != null &&
          !projects.any((project) => project.id == _projectFilter)) {
        _projectFilter = null;
      }
      setState(() {
        _chats = chats;
        _tasks = tasks;
        _interactions = interactions;
        _loading = false;
        _error = null;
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

  Future<void> _respond(
    RemoteInteractionEntry entry, {
    String? decision,
    List<List<String>>? answers,
    String? feedback,
  }) async {
    try {
      final result = await _session.respondInteraction(
        interactionId: entry.id,
        kind: entry.kind,
        // 对话里的交互需绑定会话（校验仍属于当前活动运行）；任务交互不带会话。
        sessionId: entry.taskId == null ? entry.sessionId : null,
        decision: decision,
        answers: answers,
        feedback: feedback,
      );
      if (!mounted) return;
      final message = !result.accepted
          ? '交互项已失效或已由另一端处理，已刷新状态'
          : entry.isAskUser
          ? '已提交回答'
          : entry.isPlan
          ? (decision == 'approve' ? '已批准执行方案' : '已反馈调整意见')
          : (decision == 'approve'
                ? '已在桌面批准：${entry.ruleTitle}'
                : '已在桌面拒绝：${entry.ruleTitle}');
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      await _refresh();
    }
  }

  Future<void> _openConversation(String id) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ConversationPage(session: _session, id: id),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _openTask(String taskId) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TaskDetailPage(
          session: _session,
          profile: _profile,
          taskId: taskId,
          conversationId: _chats.items
              .where((c) => c.workerTaskId == taskId)
              .firstOrNull
              ?.id,
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final path = IrohNet.pathLabel(_profile.selectedEndpoint?.endpointId ?? '');
    return Scaffold(
      appBar: AppBar(
        leading: Builder(
          builder: (ctx) => IconButton(
            tooltip: '历史对话',
            onPressed: () => Scaffold.of(ctx).openDrawer(),
            icon: Badge(
              isLabelVisible: _interactions.isNotEmpty,
              child: const Icon(Icons.menu_rounded),
            ),
          ),
        ),
        title: const Text('Nioma'),
        actions: [
          IconButton(
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: widget.onSettings,
          ),
        ],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.computer_outlined),
                title: Text(_profile.label),
                subtitle: Text('线路：$path'),
                trailing: IconButton(
                  tooltip: '刷新',
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh),
                ),
              ),
              TabBar(
                controller: _tabs,
                tabs: [
                  const Tab(text: '对话'),
                  const Tab(text: '任务'),
                  Tab(
                    text: _interactions.isEmpty
                        ? '待处理'
                        : '待处理 ${_interactions.length}',
                  ),
                ],
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    _buildChatsTab(context),
                    _buildTasksTab(context),
                    _buildInteractionsTab(context),
                  ],
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: const Text('设置'),
                onTap: () {
                  Navigator.pop(context);
                  widget.onSettings();
                },
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_loading) const LinearProgressIndicator(),
            if (_error != null)
              ErrorBanner(message: _error!, onRetry: _refresh),
            Expanded(
              child: NewConversationPage(
                session: _session,
                profile: _profile,
                loading: _loading || _error != null,
                onCreated: _openConversation,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChatsTab(BuildContext context) {
    if (_loading && _chats.items.isEmpty && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final chats = _chats.items
        .where(
          (c) =>
              (_projectFilter == null || c.projectId == _projectFilter) &&
              c.workerTaskId == null,
        )
        .toList();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 96),
        children: [
          if (_profile.projects.isNotEmpty) _projectFilterRow(context),
          for (final c in chats)
            ListTile(
              title: Text(c.title, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${_profile.projectName(c.projectId)} · ${c.pendingInteractionId != null
                    ? "等待电脑确认"
                    : c.running
                    ? "正在回复"
                    : "项目对话"}',
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.pop(context);
                _openConversation(c.id);
              },
            ),
          if (chats.isEmpty) const Center(child: Text('还没有对话')),
        ],
      ),
    );
  }

  Widget _buildTasksTab(BuildContext context) {
    final filtered = _projectFilter == null
        ? _tasks
        : _tasks
              .where((task) => task.projectId == _projectFilter)
              .toList(growable: false);
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          if (_profile.projects.isNotEmpty) _projectFilterRow(context),
          if (filtered.isEmpty) const Center(child: Text('还没有任务')),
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
                  onSelected: (_) =>
                      setState(() => _projectFilter = project.id),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _taskCard(BuildContext context, WorkerTask task) => ListTile(
    title: Text(task.input.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(
      '${_profile.projectName(task.projectId)} · ${task.statusLabel}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    onTap: () {
      Navigator.pop(context);
      _openTask(task.id);
    },
  );

  Widget _buildInteractionsTab(BuildContext context) {
    if (_loading && _interactions.isEmpty && _error == null) {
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
            message:
                '待处理项以桌面为准：审批、提问和执行方案都可以在这里回应；高危与越界写入需长按 1.5 秒再确认；策略禁止项没有批准入口。',
            icon: Icons.verified_user_outlined,
          ),
          if (_interactions.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
              child: Column(
                children: [
                  Icon(
                    Icons.verified_outlined,
                    size: 48,
                    color: theme.colorScheme.outline,
                  ),
                  const SizedBox(height: 10),
                  Text('当前没有待处理项', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 6),
                  Text(
                    '电脑上的审批、提问或执行方案等待处理时，会出现在这里；对话里的确认项也会显示在对话中。',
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
            for (final entry in _interactions)
              InteractionCard(
                key: ValueKey(entry.id),
                entry: entry,
                onRespond: (decision, {answers, feedback}) => _respond(
                  entry,
                  decision: decision.isEmpty ? null : decision,
                  answers: answers,
                  feedback: feedback,
                ),
              ),
        ],
      ),
    );
  }
}
