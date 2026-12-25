import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

/// 手机端 Iroh 网络桥：Android（Kotlin）与 iOS（Swift）实现同一组
/// `com.nioma.remote/iroh` 通道方法，差异只在原生传输绑定（iroh-android / IrohLib），
/// 协议编解码、重试、超时与长轮询策略统一在本文件，双端共用一份逻辑。
///
/// 原生侧只提供传输原语：
/// - `publicKey` / `sign`：设备身份就是本机 iroh EndpointId，私钥留在原生安全存储
///   （Android Keystore 包裹 / iOS Keychain），不与 Dart 进程共享；
/// - `connect {endpointId, ticket, timeoutMs}`：建立或复用一条到桌面的 QUIC 连接；
/// - `exchange {endpointId, path, data, writeTimeoutMs, readTimeoutMs}`：在一条双向流上
///   发一个 `{ path, data }` JSON 并读回 `{ code, body }`，只做一次尝试；
/// - `disconnect` / `path` / `relayStatus` / `shutdown`。
///
/// 契约文档见 `plugins/nioma_iroh/README.md`。
class IrohNet {
  static const MethodChannel _channel = MethodChannel('com.nioma.remote/iroh');

  // 超时只在 Dart 定义，原生按参数执行，双端不会各自漂移。
  static const int _connectTimeoutMs = 8000;
  static const int _firstAttemptTimeoutMs = 6000;
  // 桌面会话长轮询（sessions/get 带 cursor）运行中最多等待 6 秒再合并 100ms，
  // 读取等待必须高于服务端挂起时间；其它请求仍保留 6 秒快速发现失效连接。
  static const int _longPollReadTimeoutMs = 8000;
  static const int _requestTimeoutMs = 15000;

  static String? _publicKeyB64;
  static final Map<String, Map<String, dynamic>> _paths =
      <String, Map<String, dynamic>>{};
  static final Map<String, String?> _tickets = <String, String?>{};

  /// 本机设备公钥（base64 raw 32 字节），与 iroh EndpointId 一致。
  static Future<String> publicKey() async {
    final cached = _publicKeyB64;
    if (cached != null) return cached;
    final key = await _invoke<String>('publicKey');
    _publicKeyB64 = key;
    return key;
  }

  /// 用本机 iroh 身份密钥对 UTF-8 文本签名，返回 base64。
  static Future<String> signBase64(String text) async {
    final payload = base64Encode(utf8.encode(text));
    return _invoke<String>('sign', {'payload': payload});
  }

  static Future<void> connect(String endpointId, String? ticket) async {
    if (ticket != null) _tickets[endpointId] = ticket;
    await _call('connect', {
      'endpointId': endpointId,
      'ticket': _tickets[endpointId],
      'timeoutMs': _connectTimeoutMs,
    });
    await _refreshPath(endpointId);
  }

  /// 发送一条请求：`dataJson` 是已编码的 JSON 文本；返回桌面回复的 body（已解析为 Map）。
  ///
  /// 首次尝试快速失败（6 秒）；失败后拆连接重连一次，再以 15 秒超时重试。
  /// 长轮询自身读取超时只让本次请求失败，不拆连接也不重试。
  static Future<Map<String, dynamic>> request(
    String endpointId,
    String path,
    String? dataJson, {
    bool longPoll = false,
  }) async {
    final readTimeoutMs = longPoll
        ? _longPollReadTimeoutMs
        : _firstAttemptTimeoutMs;
    try {
      return await _exchange(
        endpointId,
        path,
        dataJson,
        _firstAttemptTimeoutMs,
        readTimeoutMs,
      );
    } on RemoteBridgeException catch (error) {
      // 当前平台没有原生实现等情况不重试。
      if (error.code == null) rethrow;
      if (longPoll && error.code == 'IROH_TIMEOUT') rethrow;
      await _reconnect(endpointId);
      return _exchange(
        endpointId,
        path,
        dataJson,
        _requestTimeoutMs,
        longPoll ? _longPollReadTimeoutMs : _requestTimeoutMs,
      );
    }
  }

  static Future<void> _reconnect(String endpointId) async {
    await disconnect(endpointId);
    await _call('connect', {
      'endpointId': endpointId,
      'ticket': _tickets[endpointId],
      'timeoutMs': _connectTimeoutMs,
    });
    await _refreshPath(endpointId);
  }

  static Future<Map<String, dynamic>> _exchange(
    String endpointId,
    String path,
    String? dataJson,
    int writeTimeoutMs,
    int readTimeoutMs,
  ) async {
    final raw = await _invoke<String>('exchange', {
      'endpointId': endpointId,
      'path': path,
      'data': dataJson,
      'writeTimeoutMs': writeTimeoutMs,
      'readTimeoutMs': readTimeoutMs,
    });
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      decoded = null;
    }
    if (decoded is! Map) {
      throw const FormatException('桌面返回了无法解析的响应');
    }
    final reply = Map<String, dynamic>.from(decoded);
    final body = reply['body'];
    if (body is! Map) {
      throw FormatException('桌面返回了无法解析的响应（${reply['code']}）');
    }
    return Map<String, dynamic>.from(body);
  }

  static Future<void> _refreshPath(String endpointId) async {
    try {
      final path = await _call('path', {'endpointId': endpointId});
      if (path is Map) {
        _paths[endpointId] = Map<String, dynamic>.from(path);
      } else {
        _paths.remove(endpointId);
      }
    } catch (_) {
      _paths.remove(endpointId);
      // 线路信息只用于展示，失败不影响连接。
    }
  }

  static Future<void> disconnect(String endpointId) async {
    _paths.remove(endpointId);
    try {
      await _call('disconnect', {'endpointId': endpointId});
    } catch (_) {
      // 断开连接失败不影响上层清理。
    }
  }

  /// 本机 iroh 中继连接状态（默认 n0 公共中继或自托管中继）。
  static Future<List<({String url, bool connected})>> relays() async {
    final raw = await _call('relayStatus');
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (item) =>
              (url: '${item['url']}', connected: item['connected'] == true),
        )
        .toList(growable: false);
  }

  /// 桌面线路标签：直连或中继。
  static Map<String, dynamic>? currentPath(String id) => _paths[id];

  static String compactPath(Map<String, dynamic>? path) {
    final mode = switch (path?['mode']) {
      'direct' => '直连',
      'relay' => '中继',
      _ => '已连接',
    };
    final ms = path?['rttMs'];
    return ms is int && ms > 0 ? '$mode · ${ms}ms' : mode;
  }

  static String pathLabel(String endpointId) =>
      describePath(_paths[endpointId]);

  static String describePath(Map<String, dynamic>? path) {
    if (path == null) return '尚未建立连接';
    final mode = path['mode'];
    final addr = path['addr'];
    final rtt = path['rttMs'];
    final suffix = rtt is int && rtt > 0 ? ' · ${rtt}ms' : '';
    if (mode == 'direct') {
      return addr is String && addr.isNotEmpty
          ? '直连 $addr$suffix'
          : '直连$suffix';
    }
    if (mode == 'relay') {
      return addr is String && addr.isNotEmpty
          ? '中继 $addr$suffix'
          : '中继$suffix';
    }
    return '线路未知';
  }

  static Future<Object?> _call(
    String method, [
    Map<String, Object?>? args,
  ]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } on MissingPluginException {
      throw const RemoteBridgeException('当前平台不支持 Iroh 网络模块');
    } on PlatformException catch (error) {
      throw RemoteBridgeException(
        error.message ?? error.code,
        code: error.code,
      );
    }
  }

  static Future<T> _invoke<T extends Object>(
    String method, [
    Map<String, Object?>? args,
  ]) async {
    final result = await _call(method, args);
    if (result is! T) {
      throw const RemoteBridgeException('原生网络模块没有返回结果');
    }
    return result;
  }
}

class RemoteBridgeException implements Exception {
  final String message;
  final String? code;

  const RemoteBridgeException(this.message, {this.code});

  @override
  String toString() => message;
}
