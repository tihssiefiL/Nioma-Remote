import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../api_client.dart';
import '../debug_log.dart';
import '../device_name.dart';
import '../format.dart';
import '../models.dart';
import '../signing.dart';
import '../store.dart';
import '../widgets/error_banner.dart';

/// 扫码配对：
/// 1. 扫描（或手动粘贴）Nioma 桌面生成的短时配对载荷，里面带桌面指纹与 Iroh 端点（EndpointId + ticket）；
/// 2. 手机用本机 iroh 设备密钥对 nonce 签名，经 Iroh 连接向桌面发起配对；
/// 3. 桌面确认后，电脑登记这台设备（公钥即手机 EndpointId），手机保存档案。
class PairPage extends StatefulWidget {
  const PairPage({
    super.key,
    required this.repository,
    this.initialPayload,
  });

  final ProfileRepository repository;

  /// 测试 / 手动入口：跳过相机直接进入确认步骤。
  final String? initialPayload;

  @override
  State<PairPage> createState() => _PairPageState();
}

class _PairPageState extends State<PairPage> {
  late final MobileScannerController _scannerController;
  final TextEditingController _manualController = TextEditingController();
  final TextEditingController _nameController = TextEditingController(
    text: fallbackDeviceName(),
  );

  PairingQr? _qr;
  BridgeEndpoint? _selectedEndpoint;
  bool _pairing = false;
  bool _checkingStatus = false;
  String? _statusText;
  String? _error;

  Timer? _pollTimer;
  bool _nameTouched = false;
  String _systemName = fallbackDeviceName();
  DeviceIdentity? _identity;
  RemoteApiClient? _client;

  @override
  void initState() {
    super.initState();
    _scannerController = MobileScannerController(
      formats: const [BarcodeFormat.qrCode],
      detectionSpeed: DetectionSpeed.normal,
    );
    unawaited(_loadDeviceName());
    final initial = widget.initialPayload;
    if (initial != null && initial.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final qr = PairingQr.parse(initial);
        if (qr != null) {
          _acceptQr(qr);
        } else {
          setState(() => _error = '无法识别的配对载荷，请完整粘贴桌面生成的 JSON。');
        }
      });
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _client?.close();
    _scannerController.dispose();
    _manualController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  /// 重新扫码 / 更换配对码时丢弃旧配对的设备密钥与连接。
  void _resetPairingIdentity() {
    _client?.close();
    _client = null;
    _identity = null;
  }

  Future<void> _loadDeviceName() async {
    final name = await systemDeviceName(refresh: true);
    if (!mounted) return;
    _systemName = name;
    if (_nameTouched) return;
    final current = _nameController.text.trim();
    if (current.isEmpty || current == fallbackDeviceName()) {
      _nameController.text = name;
    }
  }

  void _onDetect(BarcodeCapture capture) {
    if (_pairing || _qr != null) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.isEmpty) continue;
      final qr = PairingQr.parse(raw);
      if (qr == null) continue;
      _acceptQr(qr);
      return;
    }
  }

  void _parseManual() {
    final qr = PairingQr.parse(_manualController.text);
    if (qr == null) {
      setState(() => _error = '无法识别的配对载荷，请完整粘贴桌面生成的 JSON。');
      return;
    }
    _acceptQr(qr);
  }

  void _acceptQr(PairingQr qr) {
    if (_pairing) return;
    if (qr.expired) {
      setState(() => _error = '这个配对码已过期，请在桌面 Nioma 重新生成配对码。');
      return;
    }
    if (_qr?.sessionId != qr.sessionId) _resetPairingIdentity();
    setState(() {
      _qr = qr;
      _selectedEndpoint = qr.endpoints.where((ep) => ep.isIroh).firstOrNull;
      _error = _selectedEndpoint == null
          ? '配对码缺少连接地址，请在电脑上重新生成二维码。'
          : null;
      _statusText = null;
    });
  }

  void _resetScan() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _resetPairingIdentity();
    setState(() {
      _qr = null;
      _selectedEndpoint = null;
      _pairing = false;
      _pendingConfirm = false;
      _error = null;
      _statusText = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        _scannerController.start();
      } catch (_) {
        // 相机可能已经在运行；忽略重复启动错误。
      }
    });
  }

  void _fail(String message) {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!mounted) return;
    setState(() {
      _pairing = false;
      _statusText = null;
      _error = message;
    });
  }

  void _cancelPairing() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!mounted) return;
    setState(() {
      _pairing = false;
      _statusText = null;
      _error = null;
    });
  }

  Future<void> _startPairing() async {
    final qr = _qr;
    final endpoint = _selectedEndpoint;
    if (qr == null || endpoint == null || _pairing) return;
    if (qr.expired) {
      setState(() => _error = '配对码已过期，请在桌面重新生成。');
      return;
    }
    setState(() {
      _pairing = true;
      _error = null;
      _statusText = '正在检查本机配对…';
    });
    try {
      final existing = (await widget.repository.loadAll())
          .where(
            (profile) => profile.desktopFingerprint == qr.desktopFingerprint,
          )
          .firstOrNull;
      if (!mounted || !_pairing) return;
      if (existing != null) {
        _fail(
          '这台电脑已配对（${existing.label}），无需重复配对。请直接使用现有配对；'
          '如需重新配对，请先在电脑「设置 → 远程连接」解除绑定，并在手机设置中移除本机档案。',
        );
        return;
      }
      if (_identity == null) {
        setState(() => _statusText = '正在准备设备身份…');
        final identity = await DeviceIdentity.load();
        if (!mounted || !_pairing) return;
        _identity = identity;
      }
      final identity = _identity!;
      final signature = await identity.signBase64(qr.nonce);
      _client?.close();
      final client = RemoteApiClient(
        endpointId: endpoint.endpointId,
        ticket: endpoint.ticket,
      );
      _client = client;
      final name = _nameController.text.trim().isEmpty
          ? _systemName
          : _nameController.text.trim();
      if (mounted) setState(() => _statusText = '正在向桌面发起配对…');
      await client.pair(
        sessionId: qr.sessionId,
        code: qr.code,
        name: name,
        publicKey: identity.publicKeyB64,
        signature: signature,
      );
      if (!mounted || !_pairing) return;
      setState(() => _statusText = '等待桌面确认：请在 Nioma「设置 → 远程连接」确认这台设备');
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _poll(qr, name),
      );
      await _poll(qr, name);
    } on RemoteApiException catch (error) {
      _fail('配对失败：${error.message}');
    } on RemoteTransportException catch (error) {
      _fail('配对失败：${error.message}');
    } catch (error) {
      final detail = '${error.runtimeType}: $error';
      DebugLog.instance.add(
        DebugLogEntry(
          at: DateTime.now().millisecondsSinceEpoch,
          host: qr.desktopFingerprint,
          path: '/v1/pair',
          method: 'pair',
          ok: false,
          durationMs: 0,
          code: 'PAIR_FAILED',
          message: detail,
        ),
      );
      _fail('配对失败：$detail');
    }
  }

  bool _pendingConfirm = false;

  Future<void> _poll(PairingQr qr, String deviceName) async {
    final identity = _identity;
    final client = _client;
    if (identity == null || client == null || _checkingStatus) {
      return;
    }
    _checkingStatus = true;
    try {
      final status = await client.pairStatus(
        sessionId: qr.sessionId,
        publicKey: identity.publicKeyB64,
      );
      if (!mounted || !_pairing) return;
      if (status.isApproved) {
        final device = status.device;
        if (device == null) {
          _fail('桌面已确认，但缺少设备信息；请更新电脑端后重新配对。');
          return;
        }
        _pollTimer?.cancel();
        _pollTimer = null;
        final endpoint = _selectedEndpoint ?? qr.endpoints.first;
        final profile = DesktopProfile(
          id: device.id,
          label:
              '电脑 ${qr.desktopFingerprint.length > 6 ? qr.desktopFingerprint.substring(0, 6) : qr.desktopFingerprint}',
          desktopFingerprint: qr.desktopFingerprint,
          deviceName: device.name.isEmpty ? deviceName : device.name,
          publicKeyB64: identity.publicKeyB64,
          endpoints: [endpoint],
          selectedEndpointId: endpoint.endpointId,
          projects: const <RemoteProjectSummary>[],
          pairedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await widget.repository.save(profile);
        if (!mounted) return;
        Navigator.of(context).pop(profile);
        return;
      }
      if (status.status == 'expired') {
        _fail('配对码已过期或桌面已取消；请在桌面重新生成配对码。');
        return;
      }
      setState(() {
        _pendingConfirm = true;
        _statusText = '等待桌面确认：请在 Nioma「设置 → 远程连接」确认这台设备';
      });
    } on RemoteTransportException catch (error) {
      if (mounted) {
        setState(() => _statusText = '连接中断，重试中…（${error.message}）');
      }
    } on RemoteApiException catch (error) {
      if (error.code == 'REMOTE_PAIRING_INVALID' ||
          error.code == 'REMOTE_PAIRING_LOCKED') {
        _fail(error.message);
      } else if (mounted) {
        setState(() => _statusText = '确认结果失败：${error.message}（重试中）');
      }
    } finally {
      _checkingStatus = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('配对电脑')),
      body: _pairing
          ? _buildPairing(context)
          : _qr == null
          ? _buildScanner(context)
          : _buildConfirm(context),
    );
  }

  Widget _buildScanner(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        if (_error != null) ErrorBanner(message: _error!),
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: AspectRatio(
            aspectRatio: 1,
            child: MobileScanner(
              controller: _scannerController,
              onDetect: _onDetect,
              errorBuilder: (context, error) => Container(
                color: Colors.black,
                alignment: Alignment.center,
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.no_photography_outlined,
                      color: Colors.white70,
                      size: 40,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '相机不可用',
                      style: TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '可用下方「手动粘贴配对载荷」继续（模拟器 / 无相机环境）',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            '对准 Nioma「设置 → 远程连接」里生成的配对二维码。配对码 5 分钟内有效且只能使用一次。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('手动粘贴配对载荷', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                TextField(
                  controller: _manualController,
                  minLines: 2,
                  maxLines: 4,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: const InputDecoration(
                    hintText: '粘贴桌面生成的配对载荷 JSON',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: _parseManual,
                    icon: const Icon(Icons.content_paste),
                    label: const Text('解析载荷'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildConfirm(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final qr = _qr!;
    final expired = qr.expired;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        if (_error != null) ErrorBanner(message: _error!),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('桌面身份', style: theme.textTheme.titleSmall),
                const SizedBox(height: 6),
                Text(
                  '请核对配对码里的桌面指纹（桌面 Nioma 设置页显示同一个值）：',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  qr.desktopFingerprint,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '有效期至 ${formatDateTime(qr.expiresAt)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.outline,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _nameController,
          maxLength: 40,
          onChanged: (_) => _nameTouched = true,
          decoration: const InputDecoration(
            labelText: '这台手机的名称（显示在桌面设备列表）',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 4),
        const InfoBanner(
          message:
              '点「开始配对」后，还需要在电脑上的 Nioma「设置 → 远程连接 → 待确认配对」里确认这台设备；桌面确认后才会登记这台手机的公钥。',
          icon: Icons.verified_user_outlined,
        ),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _resetScan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('重新扫码'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed: _selectedEndpoint == null || expired
                    ? null
                    : _startPairing,
                icon: const Icon(Icons.link),
                label: Text(expired ? '配对码已过期' : '开始配对'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPairing(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final qr = _qr!;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      children: [
        const Center(
          child: SizedBox(
            width: 40,
            height: 40,
            child: CircularProgressIndicator(),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          _statusText ?? '正在配对…',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        if (_pendingConfirm)
          Text(
            '桌面确认前不会显示已配对。请到电脑上的 Nioma 设置页点按确认。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 20),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '桌面指纹',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.outline,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  qr.desktopFingerprint,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '连接方式',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.outline,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Iroh（端到端加密，直连或中继）',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        OutlinedButton(onPressed: _cancelPairing, child: const Text('取消配对')),
      ],
    );
  }
}
