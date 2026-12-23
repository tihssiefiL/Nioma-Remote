import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/conversation_cache.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/store.dart';
import 'package:nioma_remote/src/pages/conversation_page.dart';
import 'package:nioma_remote/src/widgets/error_banner.dart';
import 'debug_test.dart' show sampleProfile;

ConversationDetail snapshot(String text) => ConversationDetail({
  'session': {'id': 's', 'projectId': 'p', 'title': '测试', 'lastRunId': text},
  'cursor': 'cursor',
  'turns': [
    {'input': '问题', 'text': text, 'status': 'done'},
  ],
});

class SlowSession extends DesktopSession {
  SlowSession() : super(sampleProfile());
  final reply = Completer<ConversationDetail>();
  @override
  Future<ConversationDetail> conversation(String id) => reply.future;
}

class FakeCache extends ConversationCache {
  FakeCache() : super(MemoryKeyValueStore(), sampleProfile());
  @override
  Future<ConversationDetail?> read(String id) async => snapshot('旧消息');
  @override
  Future<void> save(ConversationDetail data) async {}
}

class DelayedCache extends FakeCache {
  final pending = Completer<ConversationDetail?>();
  @override
  Future<ConversationDetail?> read(String id) => pending.future;
}

void main() {
  testWidgets('较晚返回的本机缓存不覆盖在线回复', (tester) async {
    final session = SlowSession();
    final cache = DelayedCache();
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's', cache: cache),
      ),
    );
    session.reply.complete(snapshot('新消息'));
    await tester.pump();
    cache.pending.complete(snapshot('旧消息'));
    await tester.pump();
    expect(find.text('新消息', findRichText: true), findsOneWidget);
    expect(find.textContaining('当前显示缓存'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('断网且没有缓存时明确提示，避免一直转圈', (tester) async {
    final cache = DelayedCache()..pending.complete(null);
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(
          session: SlowSession(),
          id: 's',
          cache: cache,
          offline: true,
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('本机暂无缓存'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('重试期间显示进度且禁止重复提交，失败后可再试', (tester) async {
    final request = Completer<void>();
    var count = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ErrorBanner(
            message: '离线',
            onRetry: () {
              count++;
              return request.future;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text('重试中'));
    expect(count, 1);
    request.complete();
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
  });
  test('安全存储恢复、后台补拉、删除和移除档案', () async {
    final store = MemoryKeyValueStore();
    final s = SlowSession();
    final repo = ProfileRepository(store);
    await repo.save(s.profile);
    final cache = ConversationCache(store, s.profile);
    await cache.save(snapshot('旧'));
    final restored = ConversationCache(store, s.profile);
    expect((await restored.recent()).items.single.id, 's');
    expect((await restored.read('s'))!.turns.single.text, '旧');
    expect((await restored.read('s'))!.cursor, isNull);
    s.reply.complete(snapshot('新'));
    await restored.sync(s, ConversationList(items: [snapshot('新').session]));
    expect((await restored.read('s'))!.turns.single.text, '新');
    await restored.sync(s, const ConversationList());
    expect(await restored.read('s'), isNull);
    await restored.save(snapshot('旧'));
    await repo.remove(s.profile.id);
    expect(await restored.read('s'), isNull);
  });
  testWidgets('网络未返回时先显示缓存，恢复后替换为实时内容', (tester) async {
    final session = SlowSession();
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's', cache: FakeCache()),
      ),
    );
    await tester.pump();
    expect(find.textContaining('当前显示缓存'), findsOneWidget);
    expect(find.text('旧消息', findRichText: true), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    session.reply.complete(snapshot('新消息'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前显示缓存'), findsNothing);
    expect(find.text('新消息', findRichText: true), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
