import 'conversation.dart';

/// 与电脑端侧栏同一套归档判定（renderer/src/lib/relative-time.ts）。
const int archiveAfterDays = 30;
const int archiveAfterMs = archiveAfterDays * 24 * 60 * 60 * 1000;

/// 会话是否归入归档组：
///
/// - `archived == true`：用户手动归档；
/// - `archived == false`：用户手动取消归档，就一直留在最近列表；
/// - 缺省（旧版电脑或没操作过）：最后一次活动超过 30 天自动归档。
///   星标不参与这个判断：它只是标记，不是「别收起来」的开关。
///
/// 传 `now` 便于测试构造任意时间，不读系统时钟。
bool isConversationArchived(Conversation session, {int? now}) {
  final archived = session.archived;
  if (archived == true) return true;
  if (archived == false) return false;
  final current = now ?? DateTime.now().millisecondsSinceEpoch;
  return current - session.updatedAt >= archiveAfterMs;
}
