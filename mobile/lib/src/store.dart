import 'dart:io';

import 'conversation_cache.dart';
import 'drafts.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'models.dart';

abstract class KeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// iOS Keychain 可访问性：默认的 `unlocked` 在锁屏时读不到，
/// 会导致锁屏期间的后台通知检查读不到配对档案和开关。
const _iosStorageOptions = IOSOptions(
  accessibility: KeychainAccessibility.first_unlock,
);
const _secureStorage = FlutterSecureStorage(iOptions: _iosStorageOptions);
const _legacySecureStorage = FlutterSecureStorage();

/// 旧版本用默认 `unlocked` 写入的 Keychain 项在锁屏时不可读：
/// App 启动（此时已解锁）时把现有项逐项改写为 `first_unlock`。
Future<void> migrateKeychainAccessibility() async {
  if (!Platform.isIOS) return;
  final all = await _legacySecureStorage.readAll();
  for (final entry in all.entries) {
    await _legacySecureStorage.delete(key: entry.key);
    await _secureStorage.write(key: entry.key, value: entry.value);
  }
}

/// 手机安全存储：Android 走 Keystore 加密的私有存储，iOS 走 Keychain（首次解锁后可读）。
class SecureKeyValueStore implements KeyValueStore {
  const SecureKeyValueStore([this.storage = _secureStorage]);

  final FlutterSecureStorage storage;

  @override
  Future<String?> read(String key) => storage.read(key: key);

  @override
  Future<void> write(String key, String value) => storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => storage.delete(key: key);
}

class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// 本机已配对桌面档案的持久化（整份 JSON 存在安全存储里；私钥不离开手机）。
class ProfileRepository {
  static const String storageKey = 'nioma_remote_profiles_v1';

  final KeyValueStore store;

  ProfileRepository(this.store);

  Future<List<DesktopProfile>> loadAll() async => decodeProfiles(await store.read(storageKey));

  Future<void> save(DesktopProfile profile) async {
    final list = await loadAll();
    final next = <DesktopProfile>[
      ...list.where((item) => item.id != profile.id),
      profile,
    ];
    await store.write(storageKey, encodeProfiles(next));
  }

  Future<void> updateRoutes(DesktopProfile profile) async {
    final list = [...await loadAll()];
    final index = list.indexWhere((item) => item.id == profile.id && item.desktopFingerprint == profile.desktopFingerprint);
    if (index < 0) return;
    list[index] = list[index].copyWith(
      endpoints: profile.endpoints,
      selectedEndpointId: profile.selectedEndpointId,
    );
    await store.write(storageKey, encodeProfiles(list));
  }

  Future<void> remove(String id) async {
    final list = await loadAll();
    for(final profile in list.where((item)=>item.id==id)){
      await ConversationCache(store,profile).remove();
      // 解除配对：清掉这台设备的草稿记录（含旧键）。
      DraftStore.instance.clearDevice(profile.id);
      await DraftStore.instance.flush();
    }
    await store.write(storageKey, encodeProfiles(list.where((item) => item.id != id).toList()));
  }
}
