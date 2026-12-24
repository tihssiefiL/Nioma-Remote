import 'attachment_cache.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'api_client.dart';
import 'conversation.dart';
import 'desktop_session.dart';
import 'models.dart';
import 'store.dart';

/// 仅存已打开对话的问答文本与附件元信息，索引和正文均走本机安全存储。
class ConversationCache {
  ConversationCache(this.store, DesktopProfile p)
    : _files = AttachmentCache(p),
      prefix = 'history_v1_${_hash([p.desktopFingerprint, p.id, p.pairedAt])}';
  final AttachmentCache _files;
  final KeyValueStore store;
  final String prefix;
  static String _hash(Object v) =>
      sha256.convert(utf8.encode(jsonEncode(v))).toString();
  String _key(String id) => '${prefix}_${_hash(id)}';

  static Future<void> _queue = Future.value();
  Future<void> _write(Future<void> Function() task) =>
      _queue = _queue.then((_) => task()).catchError((Object _) {});

  Future<List<Map<String, dynamic>>> _index() async =>
      (jsonDecode(await store.read(prefix) ?? '[]') as List)
          .cast<Map<String, dynamic>>()
          .toList();

  Future<ConversationList> recent() async {
    try {
      return ConversationList(
        items: [for (final row in await _index()) Conversation(row)],
      );
    } catch (_) {
      return const ConversationList();
    }
  }

  Future<ConversationDetail?> read(String id) async {
    try {
      final raw = await store.read(_key(id));
      if (raw == null) return null;
      final data = await Isolate.run(
        () => ConversationDetail(
          jsonDecode(utf8.decode(gzip.decode(base64Decode(raw)))),
        ),
      );
      return data.session.id == id ? data : null;
    } catch (_) {
      return null;
    }
  }

  static Future<String> _compress(
    Map<String, dynamic> summary,
    List<Map<String, dynamic>> turns,
  ) => Isolate.run(
    () => base64Encode(
      gzip.encode(
        utf8.encode(jsonEncode({'session': summary, 'turns': turns})),
      ),
    ),
  );

  Future<void> save(ConversationDetail data) => _write(() async {
    final c = data.session;
    final summary = <String, dynamic>{
      'id': c.id,
      'title': c.title,
      'projectId': c.projectId,
      // 范围与工具开关随缓存保存：避免旧电脑连接时把 Chat 缓存误当项目会话清理。
      'scope': c.scope,
      if (c.tools != null) 'tools': c.tools,
      'lastRunId': c.lastRunId,
      'lastRunStatus': c.lastRunStatus,
      'partial': c.running,
    };
    // 长会话优先保留最近完整轮次。
    final turns = <Map<String, dynamic>>[];
    var chars = 0;
    for (final t in data.turns.reversed) {
      chars += t.input.length + t.text.length;
      if (turns.isNotEmpty && chars > 180000) break;
      turns.add({
        'id': t.id,
        'input': t.input,
        if (t.startedAt != null) 'startedAt': t.startedAt,
        if (t.attachments.isNotEmpty)
          'attachments': [
            for (final a in t.attachments)
              {
                'id': a.id,
                'name': a.name,
                'size': a.size,
                'mimeType': a.mimeType,
                'kind': a.kind,
                'source': a.source,
                'createdAt': a.createdAt,
              },
          ],
        'text': t.text,
        'status': t.status == 'running' ? 'cached' : t.status,
      });
    }
    final raw = await _compress(summary, turns.reversed.toList());
    final rows = await _index()
      ..removeWhere((r) => r['id'] == c.id);
    rows.insert(0, summary);
    await store.write(_key(c.id), raw);
    while (rows.length > 12) {
      await store.delete(_key(rows.removeLast()['id'] as String));
    }
    await store.write(prefix, jsonEncode(rows));
  });

  Future<void> remove([String? id]) => _write(() async {
    await _files.remove(id);
    final rows = await _index();
    for (final row in rows) {
      if (id == null || row['id'] == id) {
        await store.delete(_key(row['id'] as String));
      }
    }
    rows.removeWhere((row) => id == null || row['id'] == id);
    if (rows.isEmpty) {
      await store.delete(prefix);
    } else {
      await store.write(prefix, jsonEncode(rows));
    }
  });

  bool _syncing = false;
  // sessions/list 是完整可见集合。仅在已读会话有新终态时补拉正文。
  Future<void> sync(
    DesktopSession session,
    ConversationList list, {
    String? opened,
  }) async {
    if (_syncing) return;
    _syncing = true;
    try {
      final visible = {for (final c in list.items) c.id: c};
      final generalSupported = session.supportsGeneralSessions;
      for (final row in await _index()) {
        final id = row['id'] as String;
        final chat = visible[id];
        if (chat == null) {
          // 旧版电脑不返回通用会话：不把本机缓存的 Chat 会话当成被删除。
          if (row['scope'] == 'general' && !generalSupported) continue;
          await remove(id);
          continue;
        }
        if (id == opened ||
            chat.running ||
            (row['partial'] != true &&
                chat.lastRunId == row['lastRunId'] &&
                chat.lastRunStatus == row['lastRunStatus'] &&
                chat.title == row['title'] &&
                chat.scope == (row['scope'] ?? 'project'))) {
          continue;
        }
        try {
          final detail = await session.conversation(id);
          if (!detail.session.running && detail.session.id == id) {
            await save(detail);
          }
        } on RemoteApiException catch (e) {
          if (e.code == 'REMOTE_DEVICE_UNKNOWN') {
            await remove();
            return;
          }
          if ([
            'REMOTE_SESSION_UNAVAILABLE',
            'REMOTE_PROJECT_NOT_ALLOWED',
          ].contains(e.code)) {
            await remove(id);
          }
        }
      }
    } catch (_) {
      // 补拉失败不影响连接状态和通知。
    } finally {
      _syncing = false;
    }
  }
}
