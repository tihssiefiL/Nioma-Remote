import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/session_archive.dart';

const day = 24 * 60 * 60 * 1000;

Conversation session({int? updatedAt, bool? archived}) => Conversation({
  'id': 's1',
  'projectId': 'p1',
  'title': '对话',
  if (updatedAt != null) 'updatedAt': updatedAt,
  if (archived != null) 'archived': archived,
});

void main() {
  final now = DateTime(2026, 12, 23).millisecondsSinceEpoch;

  test('手动归档与取消归档优先于 30 天规则', () {
    expect(isConversationArchived(session(updatedAt: now, archived: true), now: now), isTrue);
    // 取消归档是明确决定：哪怕已经一年没动，也留在最近列表。
    expect(
      isConversationArchived(
        session(updatedAt: now - 400 * day, archived: false),
        now: now,
      ),
      isFalse,
    );
  });

  test('没有手动标记时超过 30 天自动归档（与电脑端同一阈值）', () {
    expect(isConversationArchived(session(updatedAt: now - 29 * day), now: now), isFalse);
    expect(
      isConversationArchived(session(updatedAt: now - 30 * day), now: now),
      isTrue,
    );
  });
}
