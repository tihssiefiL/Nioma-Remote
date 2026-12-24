import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'conversation.dart';
import 'store.dart';

/// 未读游标：按电脑 + 范围 + 会话隔离，持久化在手机本地安全存储里。
///
/// 规则：
/// - 以会话可见的最新**终态**轮次（`lastRunId` + `lastRunStatus`）为依据；
///   没有可靠终态的旧电脑（缺 `lastRunStatus`）不猜未读；
/// - 首次同步（还没有记录）把当前已有终态记为已读，不点亮历史；
/// - 流式分片、改名、星标不改变游标，因此不会增加未读；
/// - 进入详情并展示该轮后标已读；`updatedAt` 更早的旧请求返回不覆盖更新的状态；
/// - 通知去重走各自的事件标识，与本游标独立。
class UnreadTracker extends ChangeNotifier {
  UnreadTracker(this.store, this.deviceId);

  final KeyValueStore store;
  final String deviceId;

  static String keyFor(String deviceId) => 'nioma_remote_unread_v1_$deviceId';

  static String sessionKey(String scope, String sessionId) => '$scope:$sessionId';

  final Map<String, ({String run, int at})> _seen =
      <String, ({String run, int at})>{};
  bool _loaded = false;

  bool get loaded => _loaded;

  static bool _terminal(Conversation c) {
    final status = c.lastRunStatus;
    return c.lastRunId != null && c.lastRunId!.isNotEmpty &&
        status != null && status != 'running';
  }

  /// 首次加载：已有持久化记录时读回；否则把当前终态作为基线（不点亮历史）。
  Future<void> load(ConversationList chats) async {
    final raw = await store.read(keyFor(deviceId));
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final sessions = decoded['sessions'];
          if (sessions is Map) {
            for (final entry in sessions.entries) {
              final value = entry.value;
              if (value is Map && value['run'] is String) {
                _seen[entry.key as String] = (
                  run: value['run'] as String,
                  at: value['at'] is num ? (value['at'] as num).toInt() : 0,
                );
              }
            }
          }
        }
      } catch (_) {
        // 损坏的记录按首次同步处理。
      }
    } else {
      for (final chat in chats.items) {
        if (_terminal(chat)) {
          _seen[sessionKey(chat.scope, chat.id)] = (
            run: chat.lastRunId!,
            at: chat.updatedAt,
          );
        }
      }
      await _persist();
    }
    _loaded = true;
    notifyListeners();
  }

  bool isUnread(Conversation chat) {
    if (!_loaded || !_terminal(chat)) return false;
    final seen = _seen[sessionKey(chat.scope, chat.id)];
    return seen?.run != chat.lastRunId;
  }

  int unreadCount(Iterable<Conversation> chats) =>
      chats.where(isUnread).length;

  /// 已读：只在真正看到该会话最新终态轮次时调用。
  Future<void> markRead(Conversation chat) async {
    if (!_loaded || !_terminal(chat)) return;
    final key = sessionKey(chat.scope, chat.id);
    final current = _seen[key];
    if (current != null && current.run == chat.lastRunId) return;
    // 旧请求返回不得覆盖更新的状态：时间更早的读回忽略。
    if (current != null && chat.updatedAt < current.at) return;
    _seen[key] = (run: chat.lastRunId!, at: chat.updatedAt);
    notifyListeners();
    await _persist();
  }

  Future<void> clearSession(String scope, String sessionId) async {
    if (_seen.remove(sessionKey(scope, sessionId)) != null) {
      notifyListeners();
      await _persist();
    }
  }

  /// 解除配对：清掉这台电脑的全部未读记录。
  Future<void> clearDevice() async {
    _seen.clear();
    notifyListeners();
    await store.delete(keyFor(deviceId));
  }

  Future<void> _persist() async {
    await store.write(
      keyFor(deviceId),
      jsonEncode({
        'sessions': {
          for (final entry in _seen.entries)
            entry.key: {'run': entry.value.run, 'at': entry.value.at},
        },
      }),
    );
  }
}
