import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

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

  const RemoteApiClient({
    required this.baseUrl,
    required this.certFingerprint,
    this.clientCertPem,
    this.clientKeyPem,
  });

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

  Future<Map<String, dynamic>> _postEnvelope(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final client = _newHttpClient();
    try {
      final uri = Uri.parse('$_base$path');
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
        throw RemoteApiException(
          'REMOTE_INVALID_RESPONSE',
          '桌面返回了无法解析的响应（HTTP ${response.statusCode}）',
          status: response.statusCode,
        );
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
        throw RemoteApiException(code, message, status: response.statusCode);
      }
      return envelope;
    } on RemoteApiException {
      rethrow;
    } on TimeoutException {
      throw const RemoteTransportException('连接桌面超时，请检查网络或 Tailscale');
    } on HandshakeException catch (error) {
      throw RemoteTransportException('与桌面的 TLS 校验失败（${error.message}）');
    } on TlsException catch (error) {
      throw RemoteTransportException('与桌面的 TLS 连接失败（${error.message}）');
    } on SocketException catch (error) {
      throw RemoteTransportException('无法连接桌面：${error.message}');
    } on HttpException catch (error) {
      throw RemoteTransportException('连接桌面失败：${error.message}');
    } finally {
      client.close(force: true);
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
    final envelope = await _postEnvelope('/v1/rpc', body);
    return envelope['result'];
  }
}
