import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import 'debug_log.dart';
import 'models.dart';
import 'signing.dart';

class RemoteApiException implements Exception {
  final String code;
  final String message;
  final int? status;

  const RemoteApiException(this.code, this.message, {this.status});

  @override
  String toString() => message.isNotEmpty ? message : code;
}

/// 网络不可达、TLS 校验失败或超时：与桌面业务错误区分，UI 显示离线而不是「已接单」。
class RemoteTransportException implements Exception {
  final String message;

  const RemoteTransportException(this.message);

  @override
  String toString() => message;
}

/// 证书指纹：sha256(DER) 的 base64url（无填充），与桌面/Bridge 的证书指纹格式一致。
String certificateFingerprint(List<int> der) {
  final digest = crypto.sha256.convert(der);
  return base64UrlEncode(digest.bytes).replaceAll('=', '');
}

/// 手机到桌面 Bridge 的窄 HTTP 客户端：
/// - TLS 1.3 + 服务器证书固定（配对二维码里带来的指纹，不依赖系统 CA）；
/// - 配对请求不带客户端证书；桌面确认后携带 Bridge 签发的设备证书做 mTLS；
/// - 所有业务请求（/v1/rpc）按协议用设备 Ed25519 私钥对签名载荷签名。
class RemoteApiClient {
  final String baseUrl;
  final String certFingerprint;
  final String? clientCertPem;
  final String? clientKeyPem;

  RemoteApiClient({
    required this.baseUrl,
    required this.certFingerprint,
    this.clientCertPem,
    this.clientKeyPem,
  });

  HttpClient? _httpClient;

  HttpClient get _client => _httpClient ??= _newHttpClient();

  /// 关闭复用的连接（切换线路 / 释放会话时调用）。
  void close() {
    _httpClient?.close(force: true);
    _httpClient = null;
  }

  String get _base => baseUrl.replaceAll(RegExp(r'/+$'), '');

  HttpClient _newHttpClient() {
    final hasClientCert =
        clientCertPem != null && clientCertPem!.isNotEmpty && clientKeyPem != null && clientKeyPem!.isNotEmpty;
    SecurityContext? context;
    if (hasClientCert) {
      context = SecurityContext(withTrustedRoots: false);
      context.useCertificateChainBytes(utf8.encode(clientCertPem!));
      context.usePrivateKeyBytes(utf8.encode(clientKeyPem!));
    }
    final client = HttpClient(context: context)
      ..connectionTimeout = const Duration(seconds: 8);
    client.badCertificateCallback = (cert, host, port) {
      // 只信任配对二维码里固定的那张服务器证书指纹。
      return certificateFingerprint(cert.der) == certFingerprint;
    };
    return client;
  }

  String _clipMessage(String message) {
    final singleLine = message.replaceAll(RegExp(r'\s+'), ' ').trim();
    return singleLine.length <= 180 ? singleLine : '${singleLine.substring(0, 180)}…';
  }

  Future<Map<String, dynamic>> _postEnvelope(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final client = _client;
    final uri = Uri.parse('$_base$path');
    final method = body['method'] is String ? body['method'] as String : null;
    final stopwatch = Stopwatch()..start();
    var recorded = false;

    void record({required bool ok, int? status, String? code, String? message}) {
      if (recorded) return;
      recorded = true;
      // 配对轮询成功很频繁，不进入诊断日志；失败仍记录。
      if (ok && path == '/v1/pair/status') return;
      stopwatch.stop();
      DebugLog.instance.add(
        DebugLogEntry(
          at: DateTime.now().millisecondsSinceEpoch,
          host: uri.host,
          path: uri.path,
          method: method,
          ok: ok,
          httpStatus: status,
          code: code,
          message: message == null ? null : _clipMessage(message),
          durationMs: stopwatch.elapsedMilliseconds,
        ),
      );
    }

    try {
      final request = await client.postUrl(uri).timeout(timeout);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, ContentType.json.mimeType);
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(timeout);
      final text = await utf8.decodeStream(response).timeout(timeout);
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        decoded = null;
      }
      if (decoded is! Map) {
        final error = RemoteApiException(
          'REMOTE_INVALID_RESPONSE',
          '桌面返回了无法解析的响应（HTTP ${response.statusCode}）',
          status: response.statusCode,
        );
        record(ok: false, status: response.statusCode, code: error.code, message: error.message);
        throw error;
      }
      final envelope = Map<String, dynamic>.from(decoded);
      if (envelope['ok'] != true) {
        final error = envelope['error'];
        final code = error is Map && error['code'] is String
            ? error['code'] as String
            : 'REMOTE_INVALID_RESPONSE';
        final message = error is Map && error['message'] is String && (error['message'] as String).isNotEmpty
            ? error['message'] as String
            : '远程请求失败（HTTP ${response.statusCode}）';
        record(ok: false, status: response.statusCode, code: code, message: message);
        throw RemoteApiException(code, message, status: response.statusCode);
      }
      record(ok: true, status: response.statusCode);
      return envelope;
    } on RemoteApiException {
      rethrow;
    } on TimeoutException {
      const message = '连接桌面超时，请检查网络或 Tailscale';
      record(ok: false, code: 'TIMEOUT', message: message);
      throw const RemoteTransportException(message);
    } on HandshakeException catch (error) {
      final message = '与桌面的 TLS 校验失败（${error.message}）';
      record(ok: false, code: 'TLS_HANDSHAKE', message: message);
      throw RemoteTransportException(message);
    } on TlsException catch (error) {
      final message = '与桌面的 TLS 连接失败（${error.message}）';
      record(ok: false, code: 'TLS', message: message);
      throw RemoteTransportException(message);
    } on SocketException catch (error) {
      final message = '无法连接桌面：${error.message}';
      record(ok: false, code: 'SOCKET', message: message);
      throw RemoteTransportException(message);
    } on HttpException catch (error) {
      final message = '连接桌面失败：${error.message}';
      record(ok: false, code: 'HTTP', message: message);
      throw RemoteTransportException(message);
    } catch (error) {
      record(ok: false, code: 'UNEXPECTED', message: '$error');
      rethrow;
    }
  }

  /// 配对请求：一次性配对码 + 新设备公钥签名 + 客户端 TLS 公钥（由 Bridge 截留，不转发给 Nioma）。
  Future<Map<String, dynamic>> pair({
    required String sessionId,
    required String code,
    required String name,
    required String publicKey,
    required String signature,
    required String tlsPublicKeyPem,
  }) async {
    final envelope = await _postEnvelope('/v1/pair', {
      'sessionId': sessionId,
      'code': code,
      'name': name,
      'publicKey': publicKey,
      'signature': signature,
      'tlsPublicKeyPem': tlsPublicKeyPem,
    });
    return asJsonMap(envelope['result']);
  }

  /// 轮询桌面确认结果；approved 时 result 里附带 Bridge 签发的设备客户端证书 PEM。
  Future<PairStatus> pairStatus({required String sessionId, required String publicKey}) async {
    final envelope = await _postEnvelope('/v1/pair/status', {
      'sessionId': sessionId,
      'publicKey': publicKey,
    }, timeout: const Duration(seconds: 8));
    return PairStatus.fromResult(asJsonMap(envelope['result']));
  }

  /// 已配对设备的签名 RPC：返回桌面 `result`（数组、对象或基本类型）。
  Future<dynamic> rpc({
    required DeviceIdentity identity,
    required String deviceId,
    required String method,
    Object? params,
    String? requestId,
    int? issuedAt,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final id = requestId ?? newRequestId();
    final timestamp = issuedAt ?? DateTime.now().millisecondsSinceEpoch;
    final payload = remoteSigningPayload(
      requestId: id,
      deviceId: deviceId,
      method: method,
      params: params,
      issuedAt: timestamp,
    );
    final signature = await identity.signBase64(payload);
    final body = <String, dynamic>{
      'protocolVersion': 1,
      'requestId': id,
      'deviceId': deviceId,
      'method': method,
      if (params != null) 'params': params,
      'issuedAt': timestamp,
      'signature': signature,
    };
    final envelope = await _postEnvelope('/v1/rpc', body, timeout: timeout);
    return envelope['result'];
  }
}
