import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

/// 设备公钥指纹：sha256(raw 32 字节 Ed25519 公钥) 的 base64url（无填充）。
String publicKeyFingerprint(String publicKeyB64) {
  final digest = crypto.sha256.convert(base64Decode(publicKeyB64));
  return base64UrlEncode(digest.bytes).replaceAll('=', '');
}
