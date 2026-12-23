import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../notifications.dart';
import '../store.dart';
import 'desktop_page.dart';
import 'settings_page.dart';

export 'settings_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.repository});
  final ProfileRepository? repository;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final repo =
      widget.repository ?? ProfileRepository(const SecureKeyValueStore());
  List<DesktopProfile>? _profiles;
  bool _loading = true;
  bool _loadError = false;
  String? _deferredNotification;
  String? _pendingNotification;

  @override
  void initState() {
    super.initState();
    tappedNotification.addListener(_onNotificationTap);
    _load();
  }

  @override
  void dispose() {
    tappedNotification.removeListener(_onNotificationTap);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await repo.loadAll();
      if (!mounted) return;
      setState(() {
        _profiles = list;
        _loading = false;
        _loadError = false;
      });
      final deferred = _deferredNotification;
      _deferredNotification = null;
      if (deferred != null) _routeNotification(deferred);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = true;
      });
    }
  }

  void _onNotificationTap() {
    final raw = tappedNotification.value;
    if (raw == null) return;
    if (_profiles == null) {
      // 冷启动：等身份恢复（读取本机已配对档案）后再跳转。
      _deferredNotification = raw;
      return;
    }
    _routeNotification(raw);
  }

  void _routeNotification(String raw) {
    final target = NotificationTarget.parse(raw);
    if (target == null) {
      tappedNotification.value = null;
      return;
    }
    final profiles = _profiles ?? const <DesktopProfile>[];
    final match = profiles.where((p) => p.id == target.deviceId).firstOrNull;
    if (match == null) {
      // 已解绑的设备不发任何请求。
      tappedNotification.value = null;
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('这台电脑已解绑或不在本机，无法打开通知')));
      }
      return;
    }
    final active = profiles.lastOrNull;
    if (active?.id == match.id) return; // 当前电脑的 DesktopPage 自己处理
    // 切换电脑前保留草稿（DraftStore 按电脑隔离），切换后交给新 DesktopPage 跳转。
    tappedNotification.value = null;
    final reordered = [...profiles.where((p) => p.id != match.id), match];
    setState(() {
      _profiles = reordered;
      _pendingNotification = raw;
    });
    unawaited(repo.save(match).catchError((Object _) {}));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _pendingNotification = null);
    });
  }

  Future<void> settings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SettingsPage(repository: repo)),
    );
    if (!mounted) return;
    await _load();
  }

  /// 由主界面的电脑切换入口调用：保存选中电脑并刷新列表，使其成为当前电脑。
  Future<void> _switchProfile(DesktopProfile profile) async {
    await repo.save(profile);
    if (!mounted) return;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_profiles == null && _loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final profile = _profiles?.lastOrNull;
    if (profile != null) {
      return DesktopPage(
        key: ValueKey((profile.id, profile.selectedEndpoint?.endpointId)),
        profile: profile,
        profiles: _profiles ?? <DesktopProfile>[profile],
        repository: repo,
        onSwitchProfile: _switchProfile,
        onProfilesChanged: _load,
        initialNotification: _pendingNotification,
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Nioma'),
        actions: [
          IconButton(
            tooltip: '设置',
            onPressed: settings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      Text(
                        '想聊点什么？',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _loadError ? '无法读取设备，请检查设置' : '连接电脑后，就能在这里和 Nioma 对话',
                      ),
                      TextButton(
                        onPressed: settings,
                        child: const Text('前往设置'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                readOnly: true,
                onTap: settings,
                decoration: const InputDecoration(
                  hintText: '连接电脑后发送消息',
                  suffixIcon: Icon(Icons.arrow_upward_rounded),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
