import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/store.dart';

void main() {
  test('默认安全存储使用 iOS 首次解锁后可读的 Keychain 可访问性', () {
    const store = SecureKeyValueStore();
    expect(
      store.storage.iOptions.accessibility,
      KeychainAccessibility.first_unlock,
    );
  });
}
