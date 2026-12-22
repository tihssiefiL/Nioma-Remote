import '../api_client.dart';
import '../desktop_session.dart';
import '../iroh_net.dart';
import '../notifications.dart';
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
  late final repo =
      widget.repository ?? ProfileRepository(const SecureKeyValueStore());
  late Future<List<DesktopProfile>> profiles = repo.loadAll();
  Future<void> settings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SettingsPage(repository: repo)),
    );
    if (!mounted) return;
    final updatedProfiles = repo.loadAll();
    setState(() {
      profiles = updatedProfiles;
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<DesktopProfile>>(
    future: profiles,
    builder: (context, snapshot) {
      if (!snapshot.hasData &&
          snapshot.connectionState != ConnectionState.done) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      final profile = snapshot.data?.lastOrNull;
      if (profile != null) {
        return DesktopPage(
          key: ValueKey((profile.id, profile.selectedEndpoint?.endpointId)),
          profile: profile,
          repository: repo,
          onSettings: settings,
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
                          snapshot.hasError
                              ? '无法读取设备，请检查设置'
                              : '连接电脑后，就能在这里和 Nioma 对话',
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
    },
  );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.repository});

  final ProfileRepository? repository;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final ProfileRepository _repository;
  List<DesktopProfile> _profiles = const <DesktopProfile>[];
  bool _notify = false;
  bool _changing = false;
  Future<void> _toggle(bool value) async {
    setState(() => _changing = true);
    try {
      final enabled = await setNotifications(_repository.store, value);
      if (!mounted) return;
      setState(() => _notify = enabled);
      if (value && !enabled) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('请在系统设置中允许 Nioma 发送通知')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('通知设置失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _repository =
        widget.repository ?? ProfileRepository(const SecureKeyValueStore());
    _reload();
  }

  Future<void> _reload() async {
    try {
      final list = await _repository.loadAll();
      final notify = await notificationsEnabled(_repository.store);
      if (!mounted) return;
      setState(() {
        _notify = notify;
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
      MaterialPageRoute(
        builder: (_) => PairPage(repository: _repository),
      ),
    );
    if (profile == null || !mounted) return;
    // PairPage 已保存并选中新电脑，返回首页后统一刷新。
    Navigator.pop(context);
  }

  Future<void> _openDesktop(DesktopProfile profile) async {
    await _repository.save(profile);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _remove(DesktopProfile profile) async {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除本机档案？'),
        content: Text(
          '将删除这台手机上保存的「${profile.label}」设备密钥与客户端证书。桌面端的设备绑定不受影响；如需彻底断开，请在 Nioma「设置 → 远程连接」解除绑定。',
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
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _repository.remove(profile.id);
    await _reload();
  }

  Future<void> _rename(DesktopProfile profile) async {
    final result = await showDialog<({String desktopName, String deviceName})>(
      context: context,
      builder: (_) => _RenameProfileDialog(profile: profile),
    );
    if (result == null || !mounted) return;
    if (result.desktopName == profile.label &&
        result.deviceName == profile.deviceName) {
      return;
    }
    final session = DesktopSession(profile);
    try {
      final updated = await session.updateProfileNames(
        desktopName: result.desktopName,
        deviceName: result.deviceName,
      );
      final next = profile.copyWith(
        label: updated.desktopName.isEmpty
            ? result.desktopName
            : updated.desktopName,
        deviceName: updated.deviceName.isEmpty
            ? result.deviceName
            : updated.deviceName,
      );
      await _repository.save(next);
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('名称已更新')));
      }
    } on RemoteApiException catch (error) {
      final message = error.code == 'REMOTE_METHOD_UNKNOWN'
          ? '电脑端版本不支持修改名称，请更新电脑端后再试'
          : '修改失败：${error.message}';
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } on RemoteTransportException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('修改失败：${error.message}')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('修改失败：$error')));
      }
    } finally {
      session.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
        actions: [
          IconButton(
            tooltip: '调试诊断',
            icon: const Icon(Icons.bug_report_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => DebugPage(repository: _repository),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: _profiles.isEmpty
          ? null
          : FloatingActionButton.extended(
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
                  if (_error != null)
                    ErrorBanner(message: _error!, onRetry: _reload),
                  SwitchListTile(
                    title: const Text('消息通知'),
                    subtitle: const Text(
                      '提醒当前电脑的新回复、任务结束和待审批操作。后台由系统定期检查，提醒可能延迟。',
                    ),
                    value: _notify,
                    onChanged: _changing ? null : _toggle,
                  ),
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
                    for (final profile in _profiles)
                      _profileCard(context, profile),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                      child: Text(
                        '配对密钥与客户端证书只保存在本机安全存储；桌面端可在 Nioma「设置 → 远程连接」随时解除绑定。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                          height: 1.4,
                        ),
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

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        leading: CircleAvatar(
          backgroundColor: theme.colorScheme.primaryContainer,
          foregroundColor: theme.colorScheme.onPrimaryContainer,
          child: const Icon(Icons.computer),
        ),
        title: Text(
          profile.label,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('设备：${profile.deviceName}'),
              Text('桌面指纹 ${profile.shortFingerprint}…'),
              Text(
                '当前线路：${IrohNet.pathLabel(profile.selectedEndpoint?.endpointId ?? '')}',
              ),
            ],
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: '修改名称',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _rename(profile),
            ),
            IconButton(
              tooltip: '移除本机档案',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _remove(profile),
            ),
          ],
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
          Icon(
            Icons.devices_other,
            size: 64,
            color: scheme.primary.withValues(alpha: 0.8),
          ),
          const SizedBox(height: 16),
          Text(
            '还没有配对的电脑',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '在电脑上打开 Nioma「设置 → 远程连接」并启用，然后点右下角扫描电脑生成的配对二维码（或粘贴配对载荷）。手机与电脑之间走端到端加密的 Iroh 连接，无需注册账号。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: onPair,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('扫码配对电脑'),
          ),
          const SizedBox(height: 12),
          Text(
            '配对后可访问电脑上的全部项目与对话，可随时在电脑上解除绑定。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.outline,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _RenameProfileDialog extends StatefulWidget {
  const _RenameProfileDialog({required this.profile});

  final DesktopProfile profile;

  @override
  State<_RenameProfileDialog> createState() => _RenameProfileDialogState();
}

class _RenameProfileDialogState extends State<_RenameProfileDialog> {
  late final TextEditingController _desktop = TextEditingController(
    text: widget.profile.label,
  );
  late final TextEditingController _device = TextEditingController(
    text: widget.profile.deviceName,
  );

  @override
  void dispose() {
    _desktop.dispose();
    _device.dispose();
    super.dispose();
  }

  bool get _valid {
    final desktop = _desktop.text.trim();
    final device = _device.text.trim();
    return desktop.isNotEmpty &&
        device.isNotEmpty &&
        desktop.length <= 40 &&
        device.length <= 40;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修改名称'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _desktop,
            maxLength: 40,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '电脑名称（显示在手机）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _device,
            maxLength: 40,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '手机名称（显示在电脑设备列表）',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _valid
              ? () => Navigator.of(context).pop((
                  desktopName: _desktop.text.trim(),
                  deviceName: _device.text.trim(),
                ))
              : null,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
