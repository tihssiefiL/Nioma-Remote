import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

/* ---------------------- 与 JS 协议一致的稳定序列化 ---------------------- */

String _hex4(int codeUnit) => codeUnit.toRadixString(16).padLeft(4, '0');

/// 与 JS `JSON.stringify(string)` 对齐的字符串字面量（不转义非 ASCII，控制字符转义）。
String jsJsonString(String value) {
  final units = value.codeUnits;
  final sb = StringBuffer('"');
  for (var i = 0; i < units.length; i += 1) {
    final unit = units[i];
    switch (unit) {
      case 0x22:
        sb.write(r'\"');
        break;
      case 0x5c:
        sb.write(r'\\');
        break;
      case 0x08:
        sb.write(r'\b');
        break;
      case 0x0c:
        sb.write(r'\f');
        break;
      case 0x0a:
        sb.write(r'\n');
        break;
      case 0x0d:
        sb.write(r'\r');
        break;
      case 0x09:
        sb.write(r'\t');
        break;
      default:
        if (unit < 0x20) {
          sb.write('\\u${_hex4(unit)}');
        } else if (unit >= 0xd800 && unit <= 0xdbff) {
          if (i + 1 < units.length && units[i + 1] >= 0xdc00 && units[i + 1] <= 0xdfff) {
            sb.write(String.fromCharCodes([unit, units[i + 1]]));
            i += 1;
          } else {
            sb.write('\\u${_hex4(unit)}');
          }
        } else if (unit >= 0xdc00 && unit <= 0xdfff) {
          sb.write('\\u${_hex4(unit)}');
        } else {
          sb.writeCharCode(unit);
        }
    }
  }
  sb.write('"');
  return sb.toString();
}

/// 与 `packages/protocol/src/remote.ts` 的 `stableStringify` 对齐：
/// 对象键按字典序排序，数组按原顺序，数字按 JS JSON.stringify 格式输出。
String stableStringify(Object? value) {
  if (value == null) return 'null';
  if (value is String) return jsJsonString(value);
  if (value is bool) return value ? 'true' : 'false';
  if (value is num) {
    if (value is double) {
      if (value.isNaN || value.isInfinite) return 'null';
      if (value == value.roundToDouble() && value.abs() < 1e21) {
        return value.toInt().toString();
      }
    }
    return value.toString();
  }
  if (value is List) {
    return '[${value.map(stableStringify).join(',')}]';
  }
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    final entries = <String>[];
    for (final key in keys) {
      final entry = value[key];
      entries.add('${jsJsonString(key)}:${stableStringify(entry)}');
    }
    return '{${entries.join(',')}}';
  }
  return jsJsonString(value.toString());
}

/// 远程请求签名原文：与桌面 `remoteSigningPayload` 完全一致。
String remoteSigningPayload({
  required String requestId,
  required String deviceId,
  required String method,
  Object? params,
  required int issuedAt,
}) =>
    stableStringify({
      'deviceId': deviceId,
      'issuedAt': issuedAt,
      'method': method,
      'params': params,
      'requestId': requestId,
    });

/* ------------------------------ 设备身份密钥 ----------------------------- */

String randomHex(int bytes) {
  final random = Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i += 1) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

String newRequestId([String prefix = 'req']) =>
    '$prefix-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}-${randomHex(8)}';

/// 手机设备 Ed25519 身份：私钥只在手机安全存储；公钥在桌面设备表登记。
class DeviceIdentity {
  final String seedB64;
  final String publicKeyB64;

  const DeviceIdentity({required this.seedB64, required this.publicKeyB64});

  /// 生成新的设备身份；返回的 seed 需存入安全存储。
  static Future<DeviceIdentity> generate() async {
    final algorithm = Ed25519();
    final keyPair = await algorithm.newKeyPair();
    final seed = await keyPair.extractPrivateKeyBytes();
    final publicKey = await keyPair.extractPublicKey();
    return DeviceIdentity(
      seedB64: base64Encode(seed),
      publicKeyB64: base64Encode(publicKey.bytes),
    );
  }

  Future<SimpleKeyPair> _keyPair() async {
    final algorithm = Ed25519();
    return algorithm.newKeyPairFromSeed(base64Decode(seedB64));
  }

  /// 对 UTF-8 文本签名，返回 base64（标准编码）。
  Future<String> signBase64(String text) async {
    final algorithm = Ed25519();
    final keyPair = await _keyPair();
    final signature = await algorithm.sign(utf8.encode(text), keyPair: keyPair);
    return base64Encode(signature.bytes);
  }
}
