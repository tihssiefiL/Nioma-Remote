import 'dart:async';
import 'dart:convert';

import 'store.dart';

/// 草稿键：至少区分设备、范围，以及已有会话或新建目标。
///
/// - 已有会话：`conv:<device>:<scope>:<sessionId>`；
/// - 新建 Agent：`new:<device>:project:<projectId>`；
/// - 新建 Chat（通用）：`new:<device>:general`。
///
/// 旧版键（`conv:<device>:<sessionId>`、`new:<device>`）保持只读兼容：
/// 旧项目草稿仍可恢复，无项目时不猜旧草稿的目标。
class DraftKeys {
  const DraftKeys._();

  static String conversation(String deviceId, String scope, String sessionId) =>
      'conv:$deviceId:$scope:$sessionId';

  static String legacyConversation(String deviceId, String sessionId) =>
      'conv:$deviceId:$sessionId';

  static String newProject(String deviceId, String projectId) =>
      'new:$deviceId:project:$projectId';

  static String newGeneral(String deviceId) => 'new:$deviceId:general';

  static String legacyNew(String deviceId) => 'new:$deviceId';

  static String devicePrefix(String deviceId) => '$deviceId:';
}

/// 草稿缓存：输入框内容按「设备 + 范围 + 会话/新建目标」隔离。
///
/// 文本在手机本地持久化（安全存储里的一份 JSON），不同步给电脑；
/// 写入防抖保存，离开页面/后台时用 [flush] 立即落盘。
class DraftStore {
  DraftStore();
  static final DraftStore instance = DraftStore();

  static const String storageKey = 'nioma_remote_drafts_v1';

  KeyValueStore? _store;
  final Map<String, String> _texts = <String, String>{};
  Timer? _timer;
  bool _dirty = false;

  /// 接入本地安全存储并读回已有草稿；App 启动时调用一次。
  Future<void> attach(KeyValueStore store) async {
    _store = store;
    await load();
  }

  /// 从存储读回草稿（测试与启动时使用）。
  Future<void> load() async {
    final store = _store;
    if (store == null) return;
    final raw = await store.read(storageKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (entry.key is String && value is String && value.isNotEmpty) {
          // 已输入的本地内容优先：恢复不得覆盖用户刚输入的文字。
          _texts.putIfAbsent(entry.key as String, () => value);
        }
      }
    } catch (_) {
      // 损坏的草稿记录直接忽略，不影响对话。
    }
  }

  String? read(String key) => _texts[key];

  void write(String key, String? value) {
    final text = value ?? '';
    if (text.isEmpty) {
      _texts.remove(key);
    } else {
      _texts[key] = text;
    }
    _schedule();
  }

  void clear(String key) {
    _texts.remove(key);
    _schedule();
  }

  void clearAll() {
    _texts.clear();
    _schedule();
  }

  /// 解除配对：清掉这台设备的全部草稿（含旧键）。
  void clearDevice(String deviceId) {
    _texts.removeWhere(
      (key, _) =>
          key.startsWith('conv:$deviceId:') ||
          key.startsWith('new:$deviceId:') ||
          key == DraftKeys.legacyNew(deviceId),
    );
    _schedule();
  }

  /// 删除会话：清掉该会话的草稿（含旧键）。
  void clearConversation(String deviceId, String sessionId) {
    _texts.remove(DraftKeys.conversation(deviceId, 'project', sessionId));
    _texts.remove(DraftKeys.conversation(deviceId, 'general', sessionId));
    _texts.remove(DraftKeys.legacyConversation(deviceId, sessionId));
    _schedule();
  }

  void _schedule() {
    _dirty = true;
    if (_store == null) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 400), () {
      unawaited(flush());
    });
  }

  /// 立即把待写草稿落盘（离页、切后台、发送成功后调用）。
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    final store = _store;
    if (store == null || !_dirty) return;
    _dirty = false;
    await store.write(storageKey, jsonEncode(_texts));
  }
}
