import 'dart:convert';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart' as crypto;

import 'signing.dart';

/// 手机端 TLS 客户端密钥（ECDSA P-256）：
/// - 公钥 PEM（SPKI）在配对时交给 Bridge，Bridge 用它签发设备客户端证书；
/// - 私钥 PEM（PKCS#8）与证书一起存入安全存储，用于 /v1/rpc 的 mTLS。
class TlsKeyMaterial {
  final String publicKeyPem;
  final String privateKeyPem;

  const TlsKeyMaterial({required this.publicKeyPem, required this.privateKeyPem});
}

TlsKeyMaterial generateTlsKeyMaterial() {
  final pair = CryptoUtils.generateEcKeyPair();
  final publicKey = pair.publicKey as ECPublicKey;
  final privateKey = pair.privateKey as ECPrivateKey;
  return TlsKeyMaterial(
    publicKeyPem: CryptoUtils.encodeEcPublicKeyToPem(publicKey),
    privateKeyPem: CryptoUtils.encodePrivateEcdsaKeyToPkcs8(privateKey),
  );
}

class PairingKeyMaterial {
  final DeviceIdentity identity;
  final TlsKeyMaterial tls;

  const PairingKeyMaterial({required this.identity, required this.tls});
}

Future<PairingKeyMaterial> generatePairingKeys() async {
  final identity = await DeviceIdentity.generate();
  return PairingKeyMaterial(identity: identity, tls: generateTlsKeyMaterial());
}

/// 设备公钥指纹：sha256(raw 32 字节 Ed25519 公钥) 的 base64url（无填充）。
String publicKeyFingerprint(String publicKeyB64) {
  final digest = crypto.sha256.convert(base64Decode(publicKeyB64));
  return base64UrlEncode(digest.bytes).replaceAll('=', '');
}
