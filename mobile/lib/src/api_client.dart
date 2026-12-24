import 'dart:async';
import 'dart:convert';

import 'debug_log.dart';
import 'iroh_net.dart';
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

/// 网络不可达或连接中断：与桌面业务错误区分，UI 显示离线而不是「已接单」。
class RemoteTransportException implements Exception {
  final String message;

  const RemoteTransportException(this.message);

  @override
  String toString() => message;
}

/// 手机到桌面的窄客户端：每条请求经 iroh 双向流发送 JSON，按协议用设备密钥签名。
class RemoteApiClient {
  /// 桌面 iroh EndpointId（hex）。
  final String endpointId;

  /// 配对二维码里的桌面 ticket（EndpointId + 直连/中继地址）。
  final String? ticket;

  RemoteApiClient({required this.endpointId, this.ticket});

  /// 释放连接（释放会话时调用）。
  void close({bool force = true}) {
    unawaited(IrohNet.disconnect(endpointId));
  }

  String get _hostLabel =>
      endpointId.length <= 12 ? endpointId : endpointId.substring(0, 12);

  String _wirePath(String path) {
    switch (path) {
      case '/v1/rpc':
        return '';
      case '/v1/pair':
        return '/pair';
      case '/v1/pair/status':
        return '/pair/status';
      default:
        return path;
    }
  }

  String _clipMessage(String message) {
    final singleLine = message.replaceAll(RegExp(r'\s+'), ' ').trim();
    return singleLine.length <= 180
        ? singleLine
        : '${singleLine.substring(0, 180)}…';
  }

  Future<Map<String, dynamic>> _postEnvelope(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final method = body['method'] is String ? body['method'] as String : null;
    final stopwatch = Stopwatch()..start();
    var recorded = false;

    void record({required bool ok, String? code, String? message}) {
      if (recorded) return;
      recorded = true;
      // 配对轮询成功很频繁，不进入诊断日志；失败仍记录。
      if (ok && path == '/v1/pair/status') return;
      stopwatch.stop();
      DebugLog.instance.add(
        DebugLogEntry(
          at: DateTime.now().millisecondsSinceEpoch,
          host: _hostLabel,
          path: path,
          method: method,
          ok: ok,
          httpStatus: null,
          code: code,
          message: message == null ? null : _clipMessage(message),
          durationMs: stopwatch.elapsedMilliseconds,
        ),
      );
    }

    final params = body['params'];
    final longPoll =
        path == '/v1/rpc' &&
        body['method'] == 'sessions/get' &&
        params is Map &&
        params['cursor'] != null;
    try {
      await IrohNet.connect(endpointId, ticket).timeout(timeout);
      final envelope = await IrohNet.request(
        endpointId,
        _wirePath(path),
        jsonEncode(body),
        longPoll: longPoll,
      ).timeout(timeout);
      if (envelope['ok'] != true) {
        final error = envelope['error'];
        final code = error is Map && error['code'] is String
            ? error['code'] as String
            : 'REMOTE_INVALID_RESPONSE';
        final message =
            error is Map &&
                error['message'] is String &&
                (error['message'] as String).isNotEmpty
            ? error['message'] as String
            : '远程请求失败';
        record(ok: false, code: code, message: message);
        throw RemoteApiException(code, message);
      }
      record(ok: true);
      return envelope;
    } on RemoteApiException {
      rethrow;
    } on TimeoutException {
      const message = '连接桌面超时，请检查网络后重试';
      record(ok: false, code: 'TIMEOUT', message: message);
      throw const RemoteTransportException(message);
    } on RemoteBridgeException catch (error) {
      if (error.code == 'IROH_TIMEOUT') {
        const message = '连接桌面超时，请检查网络后重试';
        record(ok: false, code: 'TIMEOUT', message: message);
        throw const RemoteTransportException(message);
      }
      final message = '无法连接桌面：${error.message}';
      record(ok: false, code: 'BRIDGE', message: message);
      throw RemoteTransportException(message);
    } on FormatException catch (error) {
      final message = '桌面返回了无法解析的响应：${error.message}';
      record(ok: false, code: 'INVALID_RESPONSE', message: message);
      throw RemoteTransportException(message);
    } catch (error) {
      record(ok: false, code: 'UNEXPECTED', message: '$error');
      rethrow;
    }
  }

  /// 配对请求：一次性配对码 + 设备公钥对 nonce 的签名。
  Future<Map<String, dynamic>> pair({
    required String sessionId,
    required String code,
    required String name,
    required String publicKey,
    required String signature,
  }) async {
    final envelope = await _postEnvelope('/v1/pair', {
      'sessionId': sessionId,
      'code': code,
      'name': name,
      'publicKey': publicKey,
      'signature': signature,
    });
    return asJsonMap(envelope['result']);
  }

  /// 轮询桌面确认结果；approved 时 result 里附带桌面登记的设备信息。
  Future<PairStatus> pairStatus({
    required String sessionId,
    required String publicKey,
  }) async {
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
