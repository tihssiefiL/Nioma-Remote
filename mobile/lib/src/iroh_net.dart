import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

/// 手机端 Iroh 网络桥（Kotlin 原生模块）：设备身份、签名、连接与请求都经 MethodChannel 完成。
///
/// - 设备公钥就是本机 iroh EndpointId（32 字节 Ed25519 公钥），私钥由 Android Keystore 包裹后留在原生侧；
/// - 桌面把连接对端的 EndpointId 与登记设备公钥绑定校验，因此签名也必须用同一把 iroh 密钥；
/// - 一条请求 = 一条双向流上的 `{ path, data }` JSON，回复 `{ code, body }`。
class IrohNet {
  static const MethodChannel _channel = MethodChannel('com.nioma.remote/iroh');

  static String? _publicKeyB64;
  static final Map<String, Map<String, dynamic>> _paths =
      <String, Map<String, dynamic>>{};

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
    await _call('connect', {'endpointId': endpointId, 'ticket': ticket});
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

  /// 发送一条请求：`dataJson` 是已编码的 JSON 文本；返回桌面回复的 body（已解析为 Map）。
  static Future<Map<String, dynamic>> request(
    String endpointId,
    String path,
    String? dataJson, {
    bool longPoll = false,
  }) async {
    final raw = await _invoke<String>('request', {
      'endpointId': endpointId,
      'path': path,
      'data': dataJson,
      'longPoll': longPoll,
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
