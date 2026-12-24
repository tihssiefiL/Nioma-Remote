import '../conversation_cache.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../conversation.dart';
import '../desktop_session.dart';
import '../error_hint.dart';
import '../iroh_net.dart';
import '../models.dart';
import '../notifications.dart';
import '../session_archive.dart';
import '../store.dart';
import '../widgets/error_banner.dart';
import '../widgets/grouped_list.dart';
import '../widgets/mobile_navigation.dart';
import '../widgets/interaction_cards.dart';
import '../widgets/rename_dialog.dart';
import 'conversation_page.dart';
import 'new_conversation_page.dart';
import 'settings_page.dart';
import 'task_detail_page.dart';
import 'tasks_page.dart';

class DesktopPage extends StatefulWidget {
  const DesktopPage({
    super.key,
    required this.profile,
    this.profiles = const <DesktopProfile>[],
    required this.repository,
    required this.onSwitchProfile,
    this.onProfilesChanged,
    this.initialNotification,
    this.session,
  });

  final DesktopProfile profile;

  /// 本机已配对的全部电脑，用于顶栏切换电脑。
  final List<DesktopProfile> profiles;
  final ProfileRepository repository;

  /// 切换当前电脑（由首页保存档案并刷新）。
  final Future<void> Function(DesktopProfile profile) onSwitchProfile;

  /// 档案增删改后的刷新回调。
  final Future<void> Function()? onProfilesChanged;

  /// 切换电脑后由首页传入的通知载荷：等当前页加载后直接跳转。
  final String? initialNotification;

  /// 可注入会话实现（测试用）；省略时按当前电脑档案新建。
  final DesktopSession? session;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

class _DesktopPageState extends State<DesktopPage> with WidgetsBindingObserver {
  late DesktopProfile _profile;
  late DesktopSession _session;
  late final ConversationCache _cache;
  String? _opened;
  bool _fromCache = false;
  bool _canRestore = true;
  Future<void> _restore() async {
    final chats = await _cache.recent();
    if (!mounted ||
        !_canRestore ||
        _lastSignature != null ||
        chats.items.isEmpty) {
      return;
    }
    setState(() {
      _chats = chats;
      _fromCache = true;
    });
  }

  ConversationList _chats = const ConversationList();
  List<WorkerTask> _tasks = const <WorkerTask>[];
  List<RemoteInteractionEntry> _interactions = const <RemoteInteractionEntry>[];
  bool _loading = true;
  String? _error;

  String? _projectFilter;
  Future<void>? _inflight;
  Timer? _timer;
  final _link = ValueNotifier<(String, Map<String, dynamic>?)>(('连接中', null));
  // 按应用层在线周期计时，QUIC 自动换路或透明重建不影响用户看到的时长。
  Stopwatch? _online;
  bool _sheetOpen = false;
  bool _reconnecting = false;
  String get _endpoint => _profile.selectedEndpoint?.endpointId ?? '';

  Future<void> _reconnect() async {
    if (_reconnecting || !mounted) return;
    _reconnecting = true;
    _online = null;
    _link.value = ('重连中', null);
    try {
      await _inflight;
      if (!mounted) return;
      await IrohNet.disconnect(_endpoint);
      if (mounted) await _refresh();
    } finally {
      _reconnecting = false;
      if (mounted) _updateLink();
    }
  }

  void _updateLink() {
    if (_reconnecting) return;
    if (_error == null) {
      _online ??= Stopwatch()..start();
    } else {
      _online = null;
    }
    final path = _error == null ? IrohNet.currentPath(_endpoint) : null;
    _link.value = (_error != null ? '已断开' : IrohNet.compactPath(path), path);
  }

  int _tabIndex = 0;

  /// 是否在归档视图（与电脑端侧栏的归档入口同一套）：归档会话单独一页显示。
  bool _archiveView = false;
  String? _lastSignature;
  final ScrollController _workbenchScroll = ScrollController();
  final ScrollController _sessionsScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _profile = widget.profile;
    _session = widget.session ?? DesktopSession(_profile);
    _cache = ConversationCache(widget.repository.store, _profile);
    unawaited(_restore());
    WidgetsBinding.instance.addObserver(this);
    tappedNotification.addListener(_onTap);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final initial = widget.initialNotification;
      if (initial != null) {
        _handleNotification(initial);
      } else {
        _onTap();
      }
    });
    _refresh();
    _startTimer();
  }

  @override
  void didUpdateWidget(DesktopPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.profile.id != oldWidget.profile.id) _online = null;
    if (widget.profile.id != oldWidget.profile.id ||
        widget.profile.label != oldWidget.profile.label ||
        widget.profile.deviceName != oldWidget.profile.deviceName) {
      _profile = widget.profile;
    }
  }

  void _onTap() {
    if (!mounted) return;
    final raw = tappedNotification.value;
    if (raw == null) return;
    tappedNotification.value = null;
    _handleNotification(raw);
  }

  void _handleNotification(String raw) {
    final target = NotificationTarget.parse(raw);
    if (target == null) return;
    if (target.deviceId != _profile.id) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请在设置中切换到收到通知的电脑')));
      return;
    }
    switch (target.kind) {
      case 'pending':
        _openPending(target);
      case 'task':
        _openTask(target.targetId);
      default:
        _openConversation(target.targetId);
    }
  }

  Future<void> _openPending(NotificationTarget target) async {
    // 待处理卡片在主界面的「工作台」tab：切到工作台并刷新后校验是否已被处理。
    setState(() => _tabIndex = 0);
    await _refresh();
    if (!mounted) return;
    final exists = _interactions.any((entry) => entry.id == target.targetId);
    if (!exists) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('该待处理项已在电脑端处理或已失效')));
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!mounted) return;
      // 被其他页面盖住时不轮询，避免对话页里每 3 秒触发一次主界面刷新。
      final route = ModalRoute.of(context);
      if (_reconnecting || (route != null && !route.isCurrent && !_sheetOpen)) {
        return;
      }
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
    _workbenchScroll.dispose();
    _sessionsScroll.dispose();
    tappedNotification.removeListener(_onTap);
    _link.dispose();
    _session.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refresh() {
    final existing = _inflight;
    if (existing != null) return existing;
    if (_error != null) _link.value = ('重连中', null);
    final future = _doRefresh().whenComplete(() {
      _inflight = null;
      if (mounted) _updateLink();
    });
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
      unawaited(_cache.sync(_session, chats, opened: _opened));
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
      // 轮询结果与上次一致时不重建列表：长列表每 3 秒全量 setState 会导致滚动掉帧。
      final signature = _viewSignature(nextProfile, chats, tasks, interactions);
      final changed = _loading || _error != null || signature != _lastSignature;
      _lastSignature = signature;
      if (!changed) return;
      setState(() {
        _fromCache = false;
        _chats = chats;
        _tasks = tasks;
        _interactions = interactions;
        _loading = false;
        _error = null;
      });
    } on RemoteApiException catch (error) {
      if (error.code == 'REMOTE_DEVICE_UNKNOWN' && mounted) {
        _canRestore = false;
        _lastSignature = null;
        _chats = const ConversationList();
        _fromCache = false;
        unawaited(_cache.remove());
      }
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
      _error = withRemoteErrorHint(message);
    });
  }

  String _projectsSignature(List<RemoteProjectSummary> projects) =>
      projects.map((project) => '${project.id}:${project.name}').join('|');

  String _viewSignature(
    DesktopProfile profile,
    ConversationList chats,
    List<WorkerTask> tasks,
    List<RemoteInteractionEntry> interactions,
  ) {
    final buffer = StringBuffer()
      ..write(profile.label)
      ..write('|')
      ..write(profile.deviceName)
      ..write('|')
      ..write(profile.selectedEndpoint?.endpointId)
      ..write('|')
      ..write(_projectsSignature(profile.projects));
    for (final c in chats.items) {
      buffer
        ..write('|c:')
        ..write(c.id)
        ..write(':')
        ..write(c.title)
        ..write(':')
        ..write(c.projectId)
        ..write(':')
        ..write(c.workerTaskId)
        ..write(':')
        ..write(c.running)
        ..write(':')
        ..write(c.pendingInteractionId)
        ..write(':')
        ..write(c.lastRunStatus)
        ..write(':')
        ..write(c.starred)
        ..write(':')
        ..write(c.archived);
    }
    for (final t in tasks) {
      buffer
        ..write('|t:')
        ..write(t.id)
        ..write(':')
        ..write(t.input.title)
        ..write(':')
        ..write(t.input.mode)
        ..write(':')
        ..write(t.status)
        ..write(':')
        ..write(t.attempt);
    }
    for (final i in interactions) {
      buffer
        ..write('|i:')
        ..write(i.id)
        ..write(':')
        ..write(i.kind)
        ..write(':')
        ..write(i.expiresAt)
        ..write(':')
        ..write(i.taskId);
    }
    return buffer.toString();
  }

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

  /// 会话改名：从列表长按（或对话页的铅笔）进入；只改显示名，不动对话内容。
  Future<void> _renameConversation(Conversation conversation) async {
    final next = await showRenameDialog(
      context,
      title: '重命名对话',
      label: '对话名称',
      initialValue: conversation.title,
    );
    if (next == null || !mounted) return;
    try {
      await _session.renameConversation(conversation.id, next);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('对话名称已更新')));
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(renameErrorMessage(error))));
    }
  }

  /// 项目改名：选中某项目后，筛选行右侧的铅笔进入；只改显示名。
  Future<void> _renameProject(RemoteProjectSummary project) async {
    final next = await showRenameDialog(
      context,
      title: '重命名项目',
      label: '项目名称',
      initialValue: project.name,
    );
    if (next == null || !mounted) return;
    try {
      final updated = await _session.renameProject(project.id, next);
      if (!mounted) return;
      final updatedProfile = _profile.copyWith(
        projects: [
          for (final item in _profile.projects)
            item.id == updated.id ? updated : item,
        ],
      );
      setState(() => _profile = updatedProfile);
      unawaited(
        widget.repository.save(updatedProfile).catchError((Object _) {}),
      );
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('项目名称已更新')));
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(renameErrorMessage(error))));
    }
  }

  Future<void> _openConversation(String id) async {
    _opened = id;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ConversationPage(
          session: _session,
          id: id,
          cache: _cache,
          offline: _error != null,
        ),
      ),
    );
    _opened = null;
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

  Future<void> _openNewConversation() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (routeContext) => Scaffold(
          appBar: AppBar(title: const Text('新对话')),
          body: SafeArea(
            child: NewConversationPage(
              session: _session,
              profile: _profile,
              loading: _loading || _error != null,
              onCreated: (id) async {
                Navigator.of(routeContext).pop();
                if (mounted) await _openConversation(id);
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openTasks() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TasksPage(
          session: _session,
          profile: _profile,
          initialTasks: _tasks,
          onChanged: _refresh,
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _openComputerSheet() async {
    final theme = Theme.of(context);
    final profiles = widget.profiles.isEmpty
        ? <DesktopProfile>[widget.profile]
        : widget.profiles;
    _sheetOpen = true;
    final chosen = await showModalBottomSheet<DesktopProfile>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ValueListenableBuilder<(String, Map<String, dynamic>?)>(
                  valueListenable: _link,
                  builder: (_, link, _) => _connectionDetails(link.$1, link.$2),
                ),
                const Divider(height: 24),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 2),
                  child: Text(
                    '选择电脑',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    '切换电脑不会丢失各电脑会话的草稿。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                for (final profile in profiles) _computerTile(context, profile),
                const SizedBox(height: 6),
              ],
            ),
          ),
        );
      },
    );
    _sheetOpen = false;
    if (chosen == null || !mounted) return;
    if (chosen.id == _profile.id) return;
    await widget.onSwitchProfile(chosen);
  }

  Widget _computerTile(BuildContext context, DesktopProfile profile) {
    final theme = Theme.of(context);
    final active = profile.id == _profile.id;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: active
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerHighest,
        foregroundColor: active
            ? theme.colorScheme.onPrimaryContainer
            : theme.colorScheme.onSurfaceVariant,
        child: const Icon(Icons.computer, size: 20),
      ),
      title: Row(
        children: [
          Flexible(child: Text(profile.label, overflow: TextOverflow.ellipsis)),
          if (active) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '当前',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        active ? profile.deviceName : '设备：${profile.deviceName}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: active
          ? Icon(Icons.check_circle, color: theme.colorScheme.primary)
          : const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).pop(profile),
    );
  }

  Widget _connectionDetails(String status, Map<String, dynamic>? path) {
    final online = _online;
    final address = path?['addr'];
    final busy = status == '重连中' || status == '连接中';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '连接详情',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton.icon(
                onPressed: busy ? null : _reconnect,
                icon: busy
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh, size: 18),
                label: Text(busy ? status : '重新连接'),
              ),
            ],
          ),
          Text(status, style: Theme.of(context).textTheme.titleSmall),
          if (address is String && address.isNotEmpty)
            Text("${path?['mode'] == 'relay' ? '中继地址' : '直连地址'}  $address"),
          if (online != null && !busy) _OnlineDuration(online),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _buildAppBar(context),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (_loading) const LinearProgressIndicator(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: ErrorBanner(message: _error!, onRetry: _reconnect),
              ),
            if (_fromCache && _tabIndex != 2)
              const InfoBanner(message: '当前显示本机缓存的会话，连接后自动更新。'),
            Expanded(
              child: TabTransition(index: _tabIndex, builder: _buildTabBody),
            ),
          ],
        ),
      ),
      bottomNavigationBar: MobileNavigation(
        index: _tabIndex,
        pending: _interactions.length,
        onSelect: (index) {
          if (index == _tabIndex) return;
          setState(() {
            _tabIndex = index;
            if (index != 1) _archiveView = false;
          });
        },
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(BuildContext context) {
    if (_tabIndex == 2) {
      return AppBar(
        automaticallyImplyLeading: false,
        centerTitle: false,
        title: const Text('设置'),
      );
    }
    final theme = Theme.of(context);
    final activeTaskCount = _tasks.where((task) => !task.isTerminal).length;
    return AppBar(
      automaticallyImplyLeading: false,
      titleSpacing: 16,
      title: Row(
        children: [
          Image.asset('assets/nioma_logo.png', width: 30, height: 30),
          const SizedBox(width: 9),
          Text(
            'Nioma',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
              fontSize: 18,
            ),
          ),
        ],
      ),
      actions: [
        Center(child: _buildComputerPill(context)),
        IconButton(
          tooltip: '任务列表',
          onPressed: _openTasks,
          icon: Badge(
            isLabelVisible: activeTaskCount > 0,
            label: Text('$activeTaskCount'),
            child: const Icon(Icons.assignment_outlined),
          ),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildComputerPill(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: _openComputerSheet,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder<(String, Map<String, dynamic>?)>(
                valueListenable: _link,
                builder: (_, link, _) {
                  final status = link.$1;
                  final busy = status == '重连中' || status == '连接中';
                  final color = status == '已断开'
                      ? theme.colorScheme.error
                      : busy
                      ? Colors.orange
                      : status.startsWith('直连')
                      ? Colors.green
                      : status.startsWith('中继')
                      ? Colors.blue
                      : theme.colorScheme.primary;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (busy)
                        SizedBox.square(
                          dimension: 10,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.5,
                            color: color,
                          ),
                        )
                      else
                        Icon(Icons.circle, size: 8, color: color),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: (MediaQuery.sizeOf(context).width - 240).clamp(
                          76.0,
                          120.0,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _profile.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge,
                            ),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                status,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabBody(BuildContext context, int index) {
    switch (index) {
      case 1:
        return _buildSessionsTab(context);
      case 2:
        return SettingsPage(
          repository: widget.repository,
          embedded: true,
          active: _tabIndex == 2,
          activeProfileId: _profile.id,
          onOpenProfile: widget.onSwitchProfile,
          onProfilesChanged: widget.onProfilesChanged,
        );
      default:
        return _buildWorkbenchTab(context);
    }
  }

  Widget _sectionTitle(BuildContext context, String title, {String? hint}) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (hint != null) ...[
            const SizedBox(width: 8),
            Text(
              hint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _conversationStatus(Conversation conversation) {
    if (conversation.pendingInteractionId != null) return '等待电脑确认';
    if (conversation.running) return '正在回复';
    final runStatus = conversation.lastRunStatus;
    if (runStatus != null) {
      return switch (runStatus) {
        'done' => '已完成',
        'failed' => '失败',
        'stopped' => '已停止',
        'interrupted' => '已中断',
        'running' => '正在回复',
        _ => workerTaskStatusLabels[runStatus] ?? runStatus,
      };
    }
    return '';
  }

  Widget _conversationTile(
    BuildContext context,
    Conversation conversation, {
    bool showPendingDot = false,
  }) {
    final theme = Theme.of(context);
    final pending = conversation.pendingInteractionId != null;
    final status = _conversationStatus(conversation);
    final archived = isConversationArchived(
      conversation,
      now: DateTime.now().millisecondsSinceEpoch,
    );
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      minVerticalPadding: 10,
      title: Row(
        children: [
          if (conversation.starred) ...[
            Icon(
              Icons.star_rounded,
              size: 16,
              color: theme.colorScheme.tertiary,
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(
              conversation.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      subtitle: Row(
        children: [
          if (showPendingDot && pending) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.colorScheme.tertiary,
              ),
            ),
            const SizedBox(width: 5),
          ],
          Expanded(
            child: Text(
              [
                _profile.projectName(conversation.projectId),
                if (status.isNotEmpty) status,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      // 编辑 / 星标 / 归档 / 删除都收在行尾菜单里：手机上没有悬停图标，
      // 也不能像桌面那样把四个按钮都摆出来。
      trailing: PopupMenuButton<String>(
        tooltip: '会话操作',
        icon: const Icon(Icons.more_horiz),
        onSelected: (action) => _onConversationAction(action, conversation),
        itemBuilder: (context) => [
          _conversationMenuItem('rename', Icons.edit_outlined, '编辑'),
          _conversationMenuItem(
            'star',
            conversation.starred
                ? Icons.star_outline_rounded
                : Icons.star_rounded,
            conversation.starred ? '取消星标' : '星标',
          ),
          _conversationMenuItem(
            'archive',
            archived ? Icons.unarchive_outlined : Icons.archive_outlined,
            archived ? '取消归档' : '归档',
          ),
          _conversationMenuItem(
            'remove',
            Icons.delete_outline,
            '删除',
            color: theme.colorScheme.error,
          ),
        ],
      ),
      onTap: () => _openConversation(conversation.id),
      onLongPress: () => _renameConversation(conversation),
    );
  }

  PopupMenuItem<String> _conversationMenuItem(
    String value,
    IconData icon,
    String label, {
    Color? color,
  }) {
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Text(label, style: TextStyle(color: color)),
        ],
      ),
    );
  }

  void _onConversationAction(String action, Conversation conversation) {
    final Future<void> Function() run = switch (action) {
      'rename' => () => _renameConversation(conversation),
      'star' => () => _toggleConversationStar(conversation),
      'archive' => () => _toggleConversationArchive(conversation),
      _ => () => _removeConversation(conversation),
    };
    unawaited(run());
  }

  /// 星标 / 取消星标：纯标记，不改时间不重排；成功后刷新列表。
  Future<void> _toggleConversationStar(Conversation conversation) async {
    try {
      await _session.setConversationStarred(
        conversation.id,
        !conversation.starred,
      );
      if (!mounted) return;
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_conversationActionError(error, '星标'))),
      );
    }
  }

  /// 归档 / 取消归档：只改分组标记，对话保留；与电脑端一样收进下方的「归档」入口。
  ///
  /// 成功不弹 SnackBar：行离开最近列表、底部入口计数变化就是反馈，
  /// 弹条遮在底部反而会盖住刚出现的「归档」入口。
  Future<void> _toggleConversationArchive(Conversation conversation) async {
    final next = !isConversationArchived(conversation);
    try {
      await _session.setConversationArchived(conversation.id, next);
      if (!mounted) return;
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_conversationActionError(error, next ? '归档' : '取消归档')),
        ),
      );
    }
  }

  /// 删除会话：先确认再删；桌面端会级联移除名下子会话，磁盘记录仍保留。
  Future<void> _removeConversation(Conversation conversation) async {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除对话？'),
        content: Text(
          '「${conversation.title}」会从电脑端会话列表移除，名下的子会话一并移除；对话记录文件仍保留在磁盘上。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _session.removeConversation(conversation.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('对话已删除')));
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_conversationActionError(error, '删除'))),
      );
    }
  }

  /// 会话操作失败提示：旧版电脑没有这些 RPC 时提示升级，其余带上桌面原因。
  String _conversationActionError(Object error, String action) {
    if (error is RemoteApiException) {
      if (error.code == 'REMOTE_METHOD_UNKNOWN') {
        return '电脑端版本不支持该操作，请更新电脑端后再试';
      }
      return '$action失败：${error.message}';
    }
    return '$action失败：$error';
  }

  Widget _emptyPendingCard(BuildContext context) {
    final theme = Theme.of(context);
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.check_circle_outline,
              size: 18,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 6),
            Text(
              '暂无待处理事项或运行中的会话',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mutedNote(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildWorkbenchTab(BuildContext context) {
    if (_loading && _chats.items.isEmpty && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final chats = _chats.items.where((c) => c.workerTaskId == null).toList();
    final now = DateTime.now().millisecondsSinceEpoch;
    final running = chats.where((c) => c.running).toList();
    final recent = chats
        .where((c) => !c.running && !isConversationArchived(c, now: now))
        .toList();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        key: const PageStorageKey<String>('workbench-scroll'),
        controller: _workbenchScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPersistentHeader(
            pinned: true,
            delegate: _StickyTabHeaderDelegate(
              title: '工作台',
              action: FilledButton.tonalIcon(
                onPressed: _openNewConversation,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新对话'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            sliver: SliverMainAxisGroup(
              slivers: [
                if (!_fromCache && _interactions.isEmpty && running.isEmpty)
                  SliverToBoxAdapter(child: _emptyPendingCard(context)),
                if (_interactions.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: _sectionTitle(
                      context,
                      '待你处理 · ${_interactions.length}',
                      hint: '审批 / 提问 / 方案',
                    ),
                  ),
                  SliverList.builder(
                    itemCount: _interactions.length,
                    itemBuilder: (context, index) {
                      final entry = _interactions[index];
                      return InteractionCard(
                        key: ValueKey(entry.id),
                        entry: entry,
                        onRespond: (decision, {answers, feedback}) => _respond(
                          entry,
                          decision: decision.isEmpty ? null : decision,
                          answers: answers,
                          feedback: feedback,
                        ),
                      );
                    },
                  ),
                ],
                if (running.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: _sectionTitle(context, '正在运行 · ${running.length}'),
                  ),
                  GroupedList(
                    itemCount: running.length,
                    itemBuilder: (context, index) =>
                        _conversationTile(context, running[index]),
                  ),
                ],
                SliverToBoxAdapter(child: _sectionTitle(context, '最近会话')),
                if (recent.isEmpty)
                  SliverToBoxAdapter(child: _mutedNote(context, '还没有对话'))
                else
                  GroupedList(
                    itemCount: recent.length,
                    itemBuilder: (context, index) =>
                        _conversationTile(context, recent[index]),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSessionsTab(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading && _chats.items.isEmpty && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final chats = _chats.items
        .where(
          (c) =>
              c.workerTaskId == null &&
              (_projectFilter == null || c.projectId == _projectFilter),
        )
        .toList();
    // 与电脑端侧栏同一套分组：归档的会话收进下方「归档」入口，最近列表只留未归档的。
    final archived = chats
        .where((c) => isConversationArchived(c, now: now))
        .toList();
    final recent = chats
        .where((c) => !isConversationArchived(c, now: now))
        .toList();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        key: const PageStorageKey<String>('sessions-scroll'),
        controller: _sessionsScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPersistentHeader(
            pinned: true,
            delegate: _StickyTabHeaderDelegate(
              title: '会话',
              action: FilledButton.tonalIcon(
                onPressed: _openNewConversation,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新对话'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
            sliver: SliverMainAxisGroup(
              slivers: [
                if (_profile.projects.isNotEmpty)
                  SliverToBoxAdapter(child: _projectFilterRow(context)),
                if (_archiveView) ...[
                  SliverToBoxAdapter(
                    child: _archiveViewHeader(context, archived.length),
                  ),
                  if (archived.isEmpty)
                    SliverToBoxAdapter(child: _mutedNote(context, '归档里还没有会话。'))
                  else
                    GroupedList(
                      itemCount: archived.length,
                      itemBuilder: (context, index) => _conversationTile(
                        context,
                        archived[index],
                        showPendingDot: true,
                      ),
                    ),
                ] else ...[
                  if (recent.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 36),
                        child: Center(
                          child: Text(
                            archived.isEmpty
                                ? '该项目下还没有会话'
                                : '最近列表是空的，旧对话收在下方「归档」里。',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    GroupedList(
                      itemCount: recent.length,
                      itemBuilder: (context, index) => _conversationTile(
                        context,
                        recent[index],
                        showPendingDot: true,
                      ),
                    ),
                  // 归档入口与电脑端一样吸底：最近列表再长也不用往下翻。
                  if (archived.isNotEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: _archiveEntry(context, archived.length),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 归档入口：收在最近列表下方，带数量（与电脑端侧栏的「归档 · N」一致）。
  Widget _archiveEntry(BuildContext context, int count) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: TextButton.icon(
        onPressed: () => setState(() => _archiveView = true),
        icon: const Icon(Icons.chevron_right, size: 18),
        label: Text('归档 · $count'),
        style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
          padding: const EdgeInsets.symmetric(horizontal: 4),
        ),
      ),
    );
  }

  /// 归档视图头：返回入口 + 数量，归档会话单独一页（与电脑端归档视图一致）。
  Widget _archiveViewHeader(BuildContext context, int count) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          TextButton.icon(
            onPressed: () => setState(() => _archiveView = false),
            icon: const Icon(Icons.arrow_back, size: 16),
            label: const Text('返回'),
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.onSurfaceVariant,
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
          ),
          const Spacer(),
          Text(
            '归档 · $count',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _projectFilterRow(BuildContext context) {
    final selected = _projectFilter == null
        ? null
        : _profile.projects
              .where((project) => project.id == _projectFilter)
              .firstOrNull;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: const Text('全部项目'),
                      selected: _projectFilter == null,
                      onSelected: (_) => setState(() {
                        _projectFilter = null;
                        // 换项目就退回最近列表：归档视图的对象已经变了。
                        _archiveView = false;
                      }),
                    ),
                  ),
                  for (final project in _profile.projects)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(project.name),
                        selected: _projectFilter == project.id,
                        onSelected: (_) => setState(() {
                          _projectFilter = project.id;
                          _archiveView = false;
                        }),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // 选中某个项目后才出现铅笔：改名对象明确，不挤占未选时的筛选行。
          if (selected != null)
            IconButton(
              tooltip: '重命名项目',
              icon: const Icon(Icons.edit_outlined, size: 20),
              onPressed: () => _renameProject(selected),
            ),
        ],
      ),
    );
  }
}

class _StickyTabHeaderDelegate extends SliverPersistentHeaderDelegate {
  _StickyTabHeaderDelegate({required this.title, required this.action});

  final String title;
  final Widget action;

  @override
  double get minExtent => 58;

  @override
  double get maxExtent => 58;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final theme = Theme.of(context);
    return SizedBox(
      height: maxExtent,
      width: double.infinity,
      child: Material(
        color: theme.colorScheme.surface,
        elevation: overlapsContent ? 1 : 0,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Row(
            children: [
              Text(
                title,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              action,
            ],
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _StickyTabHeaderDelegate oldDelegate) =>
      oldDelegate.title != title || oldDelegate.action != action;
}

class _OnlineDuration extends StatefulWidget {
  const _OnlineDuration(this.watch);
  final Stopwatch watch;

  @override
  State<_OnlineDuration> createState() => _OnlineDurationState();
}

class _OnlineDurationState extends State<_OnlineDuration> {
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = widget.watch.elapsed;
    String pad(int n) => n.toString().padLeft(2, '0');
    return Text(
      '已连接  ${pad(elapsed.inHours)}:${pad(elapsed.inMinutes % 60)}:${pad(elapsed.inSeconds % 60)}',
      style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
    );
  }
}
