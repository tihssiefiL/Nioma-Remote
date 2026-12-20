import 'package:flutter/material.dart';

import '../models.dart';
import '../store.dart';
import '../widgets/error_banner.dart';
import 'debug_page.dart';
import 'desktop_page.dart';
import 'pair_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.repository});

  final ProfileRepository? repository;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final ProfileRepository _repository;
  List<DesktopProfile> _profiles = const <DesktopProfile>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _repository = widget.repository ?? ProfileRepository(const SecureKeyValueStore());
    _reload();
  }

  Future<void> _reload() async {
    try {
      final list = await _repository.loadAll();
      if (!mounted) return;
      setState(() {
        _profiles = list.reversed.toList(growable: false);
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取本机档案失败：$error';
      });
    }
  }

  Future<void> _pair() async {
    final profile = await Navigator.of(context).push<DesktopProfile>(
      MaterialPageRoute(builder: (_) => PairPage(repository: _repository)),
    );
    if (profile == null || !mounted) return;
    await _reload();
    if (!mounted) return;
    await _openDesktop(profile);
  }

  Future<void> _openDesktop(DesktopProfile profile) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => DesktopPage(profile: profile, repository: _repository)),
    );
    if (mounted) await _reload();
  }

  Future<void> _remove(DesktopProfile profile) async {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除本机档案？'),
        content: Text(
          '将删除这台手机上保存的「${profile.label}」设备密钥与客户端证书。桌面端的设备授权不受影响；如需彻底断开，请在 Nioma「设置 → 远程连接」撤销该设备。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _repository.remove(profile.id);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Nioma 远程'),
        actions: [
          IconButton(
            tooltip: '调试诊断',
            icon: const Icon(Icons.bug_report_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => DebugPage(repository: _repository)),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _pair,
        icon: const Icon(Icons.qr_code_scanner),
        label: const Text('扫码配对电脑'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _reload,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                children: [
                  if (_error != null) ErrorBanner(message: _error!, onRetry: _reload),
                  if (_profiles.isEmpty)
                    _EmptyState(onPair: _pair)
                  else ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                      child: Text(
                        '已配对的电脑',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    for (final profile in _profiles) _profileCard(context, profile),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                      child: Text(
                        '配对密钥与客户端证书只保存在本机安全存储；桌面端可在 Nioma「设置 → 远程连接」随时撤销设备。',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.outline, height: 1.4),
                      ),
                    ),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _profileCard(BuildContext context, DesktopProfile profile) {
    final theme = Theme.of(context);
    final endpoint = profile.selectedEndpoint;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        leading: CircleAvatar(
          backgroundColor: theme.colorScheme.primaryContainer,
          foregroundColor: theme.colorScheme.onPrimaryContainer,
          child: const Icon(Icons.computer),
        ),
        title: Text(profile.label, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('设备：${profile.deviceName}'),
              Text('桌面指纹 ${profile.shortFingerprint}…'),
              Text(
                endpoint == null ? '线路：未配置' : '线路：${endpoint.kindLabel} · ${endpoint.url}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        trailing: IconButton(
          tooltip: '移除本机档案',
          icon: const Icon(Icons.delete_outline),
          onPressed: () => _remove(profile),
        ),
        onTap: () => _openDesktop(profile),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onPair});

  final VoidCallback onPair;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 56, 16, 16),
      child: Column(
        children: [
          Icon(Icons.devices_other, size: 64, color: scheme.primary.withValues(alpha: 0.8)),
          const SizedBox(height: 16),
          Text('还没有配对的电脑', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
            '在电脑上打开 Nioma「设置 → 远程连接」，启用远程连接、运行 desktop-bridge 并生成配对二维码；然后用这台手机扫码配对。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: onPair,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('扫码配对电脑'),
          ),
          const SizedBox(height: 12),
          Text(
            '首版功能：查看已授权项目的 Worker 任务、提交只读任务、取消自己提交的任务、批准或拒绝待审批项。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline, height: 1.4),
          ),
        ],
      ),
    );
  }
}
