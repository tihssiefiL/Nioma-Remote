import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../desktop_session.dart';
import '../error_hint.dart';
import '../format.dart';
import '../iroh_net.dart';
import '../models.dart';
import '../notifications.dart';
import '../store.dart';
import '../widgets/error_banner.dart';
import 'debug_page.dart';
import 'pair_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.repository,
    this.embedded = false,
    this.active = true,
    this.activeProfileId,
    this.onOpenProfile,
    this.onProfilesChanged,
  });

  final ProfileRepository? repository;

  /// 嵌入主界面底部「设置」tab 时不渲染自己的 AppBar 和浮动按钮。
  final bool embedded;
  final bool active;

  /// 主界面当前电脑的 id，用于在电脑列表上标注「当前」。
  final String? activeProfileId;

  /// 嵌入模式下选中某台电脑时回调，由主界面保存并切换当前电脑。
  final Future<void> Function(DesktopProfile profile)? onOpenProfile;

  /// 档案增删改后通知主界面刷新。
  final Future<void> Function()? onProfilesChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final ProfileRepository _repository;
  List<DesktopProfile> _profiles = const <DesktopProfile>[];
  bool _notify = false;
  bool _changing = false;
  bool _timelyChanging = false;
  NotificationStatus? _status;

  Future<void> _toggleTimely(bool value) async {
    setState(() => _timelyChanging = true);
    try {
      if (value) {
        if (!_notify) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('请先开启消息通知')));
          }
          return;
        }
        final started = await TimelyNotifications.instance.start(
          _repository.store,
        );
        if (!started && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法开启及时提醒：系统限制了后台启动，请在前台重试')),
          );
        }
      } else {
        await TimelyNotifications.instance.stop(_repository.store);
      }
    } finally {
      if (mounted) setState(() => _timelyChanging = false);
      await _reload();
    }
  }

  Future<void> _sendTestNotification() async {
    final problem = await sendTestNotification(_repository.store);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(problem ?? '已安排测试通知：后台最小化后 1 秒弹出')),
    );
  }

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

  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _reload();
  }

  Future<void> _reload() async {
    try {
      final list = await _repository.loadAll();
      final notify = await notificationsEnabled(_repository.store);
      final status = await notificationStatus(_repository.store);
      if (!mounted) return;
      setState(() {
        _notify = notify;
        _status = status;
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
    // PairPage 已保存并选中新电脑，返回首页后统一刷新。
    if (widget.embedded && widget.onOpenProfile != null) {
      await widget.onOpenProfile!(profile);
      return;
    }
    Navigator.pop(context);
  }

  Future<void> _openDesktop(DesktopProfile profile) async {
    if (widget.embedded && widget.onOpenProfile != null) {
      await widget.onOpenProfile!(profile);
      return;
    }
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
          '将删除这台手机上保存的「${profile.label}」配对档案（设备公钥与端点）。桌面端的设备绑定不受影响；如需彻底断开，请在 Nioma「设置 → 远程连接」解除绑定。',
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
    await widget.onProfilesChanged?.call();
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
      await widget.onProfilesChanged?.call();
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

  void _openDebug() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => DebugPage(repository: _repository)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _buildBody(context);
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: SafeArea(child: body),
    );
  }

  Widget _group(String title, List<Widget> rows) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          Card.filled(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, row) in rows.indexed) ...[
                  if (i > 0)
                    const Divider(height: 1, indent: 16, endIndent: 16),
                  row,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final status = _status;
    final scheme = Theme.of(context).colorScheme;
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (_error != null) ErrorBanner(message: _error!, onRetry: _reload),
          if (_profiles.isEmpty)
            _EmptyState(onPair: _pair)
          else
            _group('已配对的电脑', [
              for (final profile in _profiles) _profileCard(context, profile),
              ListTile(
                leading: const Icon(Icons.qr_code_scanner),
                iconColor: scheme.primary,
                textColor: scheme.primary,
                title: const Text('扫码配对电脑'),
                onTap: _pair,
              ),
            ]),
          _group('通知', [
            SwitchListTile(
              title: const Text('消息通知'),
              subtitle: Text(
                _notify && status?.permissionGranted == false
                    ? '请在系统设置中允许通知'
                    : '新回复、任务结束和审批请求',
              ),
              value: _notify,
              onChanged: _changing ? null : _toggle,
            ),
            ListTile(
              leading: const Icon(Icons.notification_add_outlined),
              title: const Text('发送测试通知'),
              subtitle: const Text('最小化到后台后延迟 1 秒弹出一条本地通知，验证权限、通道与角标'),
              enabled: !_changing,
              onTap: _sendTestNotification,
            ),
            if (status != null) ...[
              if (status.timelySupported)
                SwitchListTile(
                  title: const Text('及时提醒'),
                  subtitle: const Text('约每 6 秒检查一次，显示常驻通知'),
                  value: status.mode == 'timely',
                  onChanged: _timelyChanging || !_notify ? null : _toggleTimely,
                ),
              if (_notify) _notificationStatusSection(context, status),
            ],
          ]),
          _group('支持', [
            ListTile(
              leading: const Icon(Icons.monitor_heart_outlined),
              title: const Text('调试诊断'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _openDebug,
            ),
          ]),
        ],
      ),
    );
  }

  Widget _notificationStatusSection(
    BuildContext context,
    NotificationStatus status,
  ) {
    final lastOk = status.lastOkAt == null
        ? '暂无'
        : formatDateTime(status.lastOkAt!);
    return ExpansionTile(
      title: const Text('通知状态'),
      subtitle: status.lastError == null
          ? null
          : Text(
              '最近检查失败，展开查看',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
      shape: const Border(),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        Text(status.permissionGranted ? '通知权限：已允许' : '通知权限：未允许'),
        Text('当前模式：${status.modeLabel}'),
        Text('最近成功检查：$lastOk'),
        if (status.lastError != null)
          Text(withRemoteErrorHint(status.lastError!)),
        const SizedBox(height: 8),
        Text(
          status.timelySupported
              ? '后台约每 15 分钟检查一次，提醒可能延迟。Android 15 及以上可能限制及时提醒的运行时长，届时自动恢复周期检查。'
              : 'iOS 由系统安排后台刷新，提醒可能延迟。',
        ),
      ],
    );
  }

  Widget _profileCard(BuildContext context, DesktopProfile profile) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
      leading: CircleAvatar(
        backgroundColor: theme.colorScheme.primaryContainer,
        foregroundColor: theme.colorScheme.onPrimaryContainer,
        child: const Icon(Icons.computer),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              profile.label,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (widget.activeProfileId == profile.id) ...[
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
        IrohNet.pathLabel(profile.selectedEndpoint?.endpointId ?? ''),
      ),
      trailing: IconButton(
        tooltip: '管理电脑',
        icon: const Icon(Icons.more_horiz),
        onPressed: () => _manage(profile),
      ),
      onTap: () => _openDesktop(profile),
    );
  }

  Future<void> _manage(DesktopProfile profile) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(profile.label),
                subtitle: Text(
                  '设备：${profile.deviceName}\n桌面指纹 ${profile.shortFingerprint}…',
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('修改名称'),
                onTap: () => Navigator.pop(context, 'rename'),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('移除本机档案'),
                textColor: Theme.of(context).colorScheme.error,
                iconColor: Theme.of(context).colorScheme.error,
                onTap: () => Navigator.pop(context, 'remove'),
              ),
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('设备身份与配对档案保存在本机安全存储中。要解除绑定，请在电脑端打开「设置 → 远程连接」。'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') await _rename(profile);
    if (action == 'remove') await _remove(profile);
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
            '在电脑上打开 Nioma「设置 → 远程连接」并启用，然后扫描二维码或粘贴配对码。',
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
