import '../iroh_net.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_client.dart';
import '../debug_log.dart';
import '../format.dart';
import '../identity.dart';
import '../models.dart';
import '../signing.dart';
import '../store.dart';
import '../widgets/error_banner.dart';

const String _appVersion = '1.0.0+1';

class _EndpointTestResult {
  final bool loading;
  final bool? ok;
  final int? ms;
  final String? detail;

  const _EndpointTestResult.loading()
    : loading = true,
      ok = null,
      ms = null,
      detail = null;

  const _EndpointTestResult.done({
    required this.ok,
    required this.ms,
    this.detail,
  }) : loading = false;
}

/// 调试诊断页：
/// - 展示本机档案摘要（不含私钥/证书内容/配对码）；
/// - 逐线路测试 hello（TLS 固定指纹 + mTLS + 设备签名），显示延迟与错误；
/// - 查看最近请求日志（方法/主机/结果/错误码/耗时）并一键复制诊断信息。
class DebugPage extends StatefulWidget {
  const DebugPage({super.key, required this.repository});

  final ProfileRepository repository;

  @override
  State<DebugPage> createState() => _DebugPageState();
}

class _DebugPageState extends State<DebugPage> {
  List<DesktopProfile> _profiles = const <DesktopProfile>[];
  List<({String url, bool connected})> _relays = const [];
  final Map<String, _EndpointTestResult> _results =
      <String, _EndpointTestResult>{};
  final Set<String> _testingAll = <String>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final profiles = await widget.repository.loadAll();
      var relays = const <({String url, bool connected})>[];
      try {
        relays = await IrohNet.relays();
      } catch (_) {
        // 中继状态只用于诊断；平台通道不可用或端点未启动时忽略。
      }
      if (!mounted) return;
      setState(() {
        _profiles = profiles.reversed.toList(growable: false);
        _relays = relays;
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

  String _key(DesktopProfile profile, BridgeEndpoint endpoint) =>
      '${profile.id}|${endpoint.endpointId}';

  Future<void> _testEndpoint(
    DesktopProfile profile,
    BridgeEndpoint endpoint,
  ) async {
    final key = _key(profile, endpoint);
    setState(() => _results[key] = const _EndpointTestResult.loading());
    final stopwatch = Stopwatch()..start();
    try {
      final client = RemoteApiClient(
        endpointId: endpoint.endpointId,
        ticket: endpoint.ticket,
      );
      final identity = DeviceIdentity(publicKeyB64: profile.publicKeyB64);
      final result = await client.rpc(
        identity: identity,
        deviceId: profile.id,
        method: 'hello',
        timeout: const Duration(seconds: 5),
      );
      stopwatch.stop();
      final version = result is Map && result['protocolVersion'] != null
          ? '协议 v${result['protocolVersion']}'
          : '连接正常';
      if (!mounted) return;
      setState(() {
        _results[key] = _EndpointTestResult.done(
          ok: true,
          ms: stopwatch.elapsedMilliseconds,
          detail: version,
        );
      });
    } on RemoteApiException catch (error) {
      stopwatch.stop();
      if (!mounted) return;
      setState(() {
        _results[key] = _EndpointTestResult.done(
          ok: false,
          ms: stopwatch.elapsedMilliseconds,
          detail: '${error.code}：${error.message}',
        );
      });
    } on RemoteTransportException catch (error) {
      stopwatch.stop();
      if (!mounted) return;
      setState(() {
        _results[key] = _EndpointTestResult.done(
          ok: false,
          ms: stopwatch.elapsedMilliseconds,
          detail: error.message,
        );
      });
    } catch (error) {
      stopwatch.stop();
      if (!mounted) return;
      setState(() {
        _results[key] = _EndpointTestResult.done(
          ok: false,
          ms: stopwatch.elapsedMilliseconds,
          detail: '$error',
        );
      });
    }
  }

  Future<void> _testAll(DesktopProfile profile) async {
    if (_testingAll.contains(profile.id)) return;
    setState(() => _testingAll.add(profile.id));
    try {
      for (final endpoint in profile.endpoints.where((ep) => ep.isIroh)) {
        if (!mounted) return;
        await _testEndpoint(profile, endpoint);
      }
    } finally {
      if (mounted) setState(() => _testingAll.remove(profile.id));
    }
  }

  String _safePublicKeyFingerprint(String publicKeyB64) {
    try {
      return publicKeyFingerprint(publicKeyB64);
    } catch (_) {
      return '（无法计算）';
    }
  }

  String _resultText(DesktopProfile profile, BridgeEndpoint endpoint) {
    final result = _results[_key(profile, endpoint)];
    if (result == null) return '未测试';
    if (result.loading) return '测试中…';
    final detail = result.detail == null || result.detail!.isEmpty
        ? ''
        : ' · ${result.detail}';
    return '${result.ok == true ? '成功' : '失败'} ${result.ms ?? 0} ms$detail';
  }

  String _buildDiagnosticsText() {
    final logs = DebugLog.instance.entries;
    final lines = <String>[
      'Nioma 远程诊断信息',
      '时间：${DateTime.now().toIso8601String()}',
      '应用版本：$_appVersion',
      '平台：${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      'Iroh 中继：${_relays.isEmpty ? '无' : ''}',
      ..._relays.map(
        (relay) => '  ${relay.url} ${relay.connected ? '已连接' : '未连接'}',
      ),
      '已配对桌面：${_profiles.length}',
      '',
    ];
    for (final profile in _profiles) {
      lines.addAll([
        '桌面：${profile.label}',
        '  设备 ID：${profile.id}',
        '  手机名称：${profile.deviceName}',
        '  桌面指纹：${profile.desktopFingerprint}',
        '  设备公钥指纹：${_safePublicKeyFingerprint(profile.publicKeyB64)}',
        '  配对时间：${formatDateTime(profile.pairedAt)}',
        '  项目：${profile.projects.isEmpty ? '无' : profile.projects.map((project) => '${project.name}(${project.id})').join('、')}',
        '  桌面端点：${profile.selectedEndpoint?.endpointId ?? '（无）'}',
        '  线路模式：${IrohNet.pathLabel(profile.selectedEndpoint?.endpointId ?? '')}',
        '  线路测试：',
      ]);
      for (final endpoint in profile.endpoints.where((ep) => ep.isIroh)) {
        lines.add(
          '    [${endpoint.kindLabel}] ${endpoint.endpointId}：${_resultText(profile, endpoint)}',
        );
      }
      lines.add('');
    }
    lines.add('最近请求日志（${logs.length} 条）：');
    if (logs.isEmpty) {
      lines.add('  （无）');
    } else {
      for (final entry in logs) {
        lines.add('  ${entry.toLine()}');
      }
    }
    return lines.join('\n');
  }

  Future<void> _copyDiagnostics() async {
    await Clipboard.setData(ClipboardData(text: _buildDiagnosticsText()));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已复制诊断信息（不含密钥与正文）')));
  }

  void _clearLog() {
    DebugLog.instance.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('调试诊断'),
        actions: [
          IconButton(
            tooltip: '复制诊断信息',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: _copyDiagnostics,
          ),
          IconButton(
            tooltip: '清空日志',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: _clearLog,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 32),
              children: [
                const InfoBanner(
                  message:
                      '仅用于排查连接问题：日志只记录请求方法、主机、结果、错误码与耗时，不包含私钥、证书内容、签名、任务正文或审批命令。',
                  icon: Icons.privacy_tip_outlined,
                ),
                if (_error != null)
                  ErrorBanner(message: _error!, onRetry: _load),
                Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '运行环境',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _kv(context, '应用版本', _appVersion),
                        _kv(
                          context,
                          '平台',
                          '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
                        ),
                        _kv(context, '已配对桌面', '${_profiles.length}'),
                        _kv(
                          context,
                          '请求日志',
                          '${DebugLog.instance.entries.length} / ${DebugLog.maxEntries}',
                        ),
                      ],
                    ),
                  ),
                ),
                if (_profiles.isEmpty)
                  const InfoBanner(message: '还没有已配对桌面：先回到首页扫码或手动粘贴配对载荷。')
                else
                  for (final profile in _profiles)
                    _profileCard(context, profile),
                _logCard(context),
              ],
            ),
    );
  }

  Widget _kv(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(value, style: theme.textTheme.bodySmall),
          ),
        ],
      ),
    );
  }

  Widget _profileCard(BuildContext context, DesktopProfile profile) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final testingAll = _testingAll.contains(profile.id);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.computer, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    profile.label,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _kv(context, '设备 ID', profile.id),
            _kv(context, '手机名称', profile.deviceName),
            _kv(context, '桌面指纹', profile.desktopFingerprint),
            _kv(
              context,
              '设备公钥指纹',
              _safePublicKeyFingerprint(profile.publicKeyB64),
            ),
            _kv(context, '配对时间', formatDateTime(profile.pairedAt)),
            _kv(
              context,
              '当前线路',
              IrohNet.pathLabel(profile.selectedEndpoint?.endpointId ?? ''),
            ),
            _kv(
              context,
              'Iroh 中继',
              _relays.isEmpty
                  ? '暂无'
                  : _relays
                        .map(
                          (relay) =>
                              '${relay.url}（${relay.connected ? '已连接' : '未连接'}）',
                        )
                        .join('；'),
            ),
            _kv(
              context,
              '项目',
              profile.projects.isEmpty
                  ? '无'
                  : profile.projects.map((project) => project.name).join('、'),
            ),
            const Divider(height: 22),
            Text(
              'Iroh 连接',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.outline,
              ),
            ),
            const SizedBox(height: 4),
            for (final endpoint in profile.endpoints.where((ep) => ep.isIroh))
              _endpointRow(context, profile, endpoint),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: testingAll ? null : () => _testAll(profile),
              icon: testingAll
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.network_check),
              label: Text(testingAll ? '测试中…' : '测试连接'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _endpointRow(
    BuildContext context,
    DesktopProfile profile,
    BridgeEndpoint endpoint,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final result = _results[_key(profile, endpoint)];
    final selected = endpoint.endpointId == profile.selectedEndpointId;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 16,
                color: selected ? scheme.primary : scheme.outline,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(endpoint.kindLabel, style: theme.textTheme.bodySmall),
                    Text(
                      endpoint.ticket,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (result != null && result.loading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                TextButton(
                  onPressed: () => _testEndpoint(profile, endpoint),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('测试'),
                ),
            ],
          ),
          if (result != null && !result.loading)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    result.ok == true
                        ? Icons.check_circle
                        : Icons.error_outline,
                    size: 14,
                    color: result.ok == true
                        ? (theme.brightness == Brightness.dark
                              ? const Color(0xFF7BD88F)
                              : const Color(0xFF2E7D32))
                        : scheme.error,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: SelectableText(
                      _resultText(profile, endpoint),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: result.ok == true
                            ? scheme.onSurfaceVariant
                            : scheme.error,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _logCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = DebugLog.instance.entries;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '最近请求日志',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: entries.isEmpty ? null : _clearLog,
                  child: const Text('清空'),
                ),
              ],
            ),
            if (entries.isEmpty)
              Text(
                '暂无请求日志；执行连接测试或返回桌面页操作后会出现。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              SelectableText(
                entries.map((entry) => entry.toLine()).join('\n'),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                  height: 1.5,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
