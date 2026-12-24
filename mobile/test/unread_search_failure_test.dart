import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/desktop_page.dart';
import 'package:nioma_remote/src/store.dart';
import 'package:nioma_remote/src/unread.dart';

import 'debug_test.dart' show sampleProfile;

Conversation _chat(
  String id, {
  String scope = 'project',
  String? lastRunId,
  String? lastRunStatus,
  int updatedAt = 1000,
  String title = '对话',
}) => Conversation({
  'id': id,
  'projectId': scope == 'general' ? '' : 'p1',
  'scope': scope,
  'title': title,
  'running': false,
  'updatedAt': updatedAt,
  if (lastRunId != null) 'lastRunId': lastRunId,
  if (lastRunStatus != null) 'lastRunStatus': lastRunStatus,
});

void main() {
  group('未读游标', () {
    test('首次同步不点亮历史；新的终态轮次才未读，进入详情后标已读', () async {
      final store = MemoryKeyValueStore();
      final tracker = UnreadTracker(store, 'rd-1');
      await tracker.load(ConversationList(items: [_chat('s1', lastRunId: 'r1', lastRunStatus: 'done')]));
      expect(tracker.isUnread(_chat('s1', lastRunId: 'r1', lastRunStatus: 'done')), isFalse);

      // 新的完成轮次 → 未读
      final newer = _chat('s1', lastRunId: 'r2', lastRunStatus: 'done', updatedAt: 2000);
      expect(tracker.isUnread(newer), isTrue);
      // 流式分片（running）与改名、星标不增加未读
      expect(tracker.isUnread(_chat('s1', lastRunId: 'r2', lastRunStatus: 'running', updatedAt: 2000)), isFalse);
      expect(tracker.isUnread(_chat('s1', lastRunId: 'r2', lastRunStatus: 'done', updatedAt: 2000, title: '改名')), isTrue);
      // 没有可靠终态的旧电脑不猜未读
      expect(tracker.isUnread(_chat('s1', lastRunId: 'r3')), isFalse);

      await tracker.markRead(newer);
      expect(tracker.isUnread(newer), isFalse);

      // 旧请求返回（更早的 updatedAt）不得覆盖更新的状态
      await tracker.markRead(_chat('s1', lastRunId: 'r-very-old', lastRunStatus: 'done', updatedAt: 100));
      expect(tracker.isUnread(newer), isFalse);
    });

    test('按电脑、范围与会话隔离，并持久化读回', () async {
      final store = MemoryKeyValueStore();
      final a = UnreadTracker(store, 'rd-a');
      await a.load(const ConversationList());

      final general = _chat('g1', scope: 'general', lastRunId: 'rg1', lastRunStatus: 'done', updatedAt: 3000);
      final project = _chat('g1', lastRunId: 'rp1', lastRunStatus: 'done', updatedAt: 3000);
      // 另一台电脑首次同步（基线）后，这些终态视为已读，不串到这台设备
      final b = UnreadTracker(store, 'rd-b');
      await b.load(ConversationList(items: [general, project]));
      expect(b.isUnread(general), isFalse);
      expect(a.isUnread(general), isTrue);
      await a.markRead(general);
      expect(a.isUnread(general), isFalse);
      // 同名会话在另一范围仍独立
      expect(a.isUnread(project), isTrue);

      final reloaded = UnreadTracker(store, 'rd-a');
      await reloaded.load(ConversationList(items: [general, project]));
      expect(reloaded.isUnread(general), isFalse);
      // 读取记录持久化后仍为已读；清除记录（删会话）后重新读到该终态才算未读
      expect(reloaded.isUnread(project), isTrue);
      await reloaded.markRead(general);
      expect(reloaded.isUnread(general), isFalse);
      await reloaded.clearSession('general', 'g1');
      expect(reloaded.isUnread(general), isTrue);
    });
  });

  group('工作台失败聚合与搜索', () {
    testWidgets('失败分区聚合会话与 Worker 任务，不重复', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final profile = sampleProfile();
      final repo = ProfileRepository(MemoryKeyValueStore());
      await repo.save(profile);
      final session = _FeatureSession();
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopPage(
            profile: profile,
            profiles: [profile],
            repository: repo,
            onSwitchProfile: (_) async {},
            session: session,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('失败 · 2'), findsOneWidget);
      expect(find.text('失败的项目会话'), findsOneWidget);
      expect(find.text('失败的 Worker 任务'), findsOneWidget);
      // 重跑成功后移出失败分区
      session.chats = [
        {
          'id': 'p-fail',
          'projectId': 'p1',
          'scope': 'project',
          'title': '失败的项目会话',
          'running': false,
          'updatedAt': 2000,
          'lastRunId': 'r3',
          'lastRunStatus': 'done',
        },
        {
          'id': 'g-ok',
          'projectId': '',
          'scope': 'general',
          'title': '成功的 Chat',
          'running': false,
          'updatedAt': 3000,
          'lastRunId': 'rg',
          'lastRunStatus': 'done',
        },
      ];
      session.tasks = [
        {
          'id': 't-done',
          'projectId': 'p1',
          'status': 'completed',
          'attempt': 2,
          'createdAt': 1,
          'input': {'title': '失败的 Worker 任务', 'description': 'x', 'mode': 'readonly'},
        },
      ];
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('失败 ·'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('会话搜索走电脑端，点击结果打开会话', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final profile = sampleProfile();
      final repo = ProfileRepository(MemoryKeyValueStore());
      await repo.save(profile);
      final session = _FeatureSession();
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopPage(
            profile: profile,
            profiles: [profile],
            repository: repo,
            onSwitchProfile: (_) async {},
            session: session,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('会话'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byTooltip('搜索会话'));
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'Node');
      await tester.pump();
      await tester.tap(find.text('搜索'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.searchCalls, contains('Node/project'));
      expect(find.text('命中标题'), findsOneWidget);
      expect(find.textContaining('命中片段'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

class _FeatureSession extends DesktopSession {
  _FeatureSession() : super(sampleProfile());

  List<Map<String, dynamic>> chats = [
    {
      'id': 'p-fail',
      'projectId': 'p1',
      'scope': 'project',
      'title': '失败的项目会话',
      'running': false,
      'updatedAt': 2000,
      'lastRunId': 'r2',
      'lastRunStatus': 'failed',
    },
    {
      'id': 'g-ok',
      'projectId': '',
      'scope': 'general',
      'title': '成功的 Chat',
      'running': false,
      'updatedAt': 3000,
      'lastRunId': 'rg',
      'lastRunStatus': 'done',
    },
  ];
  List<Map<String, dynamic>> tasks = [
    {
      'id': 't-fail',
      'projectId': 'p1',
      'status': 'failed',
      'attempt': 1,
      'createdAt': 1,
      'finishedAt': 2000,
      'error': '执行失败',
      'input': {'title': '失败的 Worker 任务', 'description': 'x', 'mode': 'write'},
    },
    {
      'id': 't-wait',
      'projectId': 'p1',
      'status': 'waiting_approval',
      'attempt': 1,
      'createdAt': 1,
      'input': {'title': '等待审批任务', 'description': 'x', 'mode': 'write'},
    },
  ];
  final searchCalls = <String>[];

  @override
  bool get supportsGeneralSessions => true;

  @override
  bool get supportsSetTools => true;

  @override
  bool get supportsStop => true;

  @override
  bool get supportsSearch => true;

  @override
  Future<RemoteProfileNames?> getProfileNames() async => null;

  @override
  Future<List<RemoteProjectSummary>> listProjects() async => const [
    RemoteProjectSummary(id: 'p1', name: '项目一'),
  ];

  @override
  Future<List<WorkerTask>> listTasks({String? projectId, int? limit}) async => [
    for (final task in tasks) WorkerTask.fromJson(task),
  ];

  @override
  Future<List<RemoteInteractionEntry>> listInteractions({
    String? projectId,
    String? taskId,
    String? sessionId,
  }) async => const [];

  @override
  Future<ConversationList> conversations() async => ConversationList(
    items: [for (final item in chats) Conversation(Map.of(item))],
  );

  @override
  Future<ConversationDetail> conversation(String id) async => ConversationDetail({
    'session': Map.of(chats.firstWhere((item) => item['id'] == id)),
    'turns': const [],
  });

  @override
  Future<({List<RemoteSearchHit> items, String? nextCursor})>
  searchConversations({
    required String query,
    String? scope,
    String? projectId,
    String archived = 'active',
    String? cursor,
    int? limit,
  }) async {
    searchCalls.add('$query/${scope ?? 'all'}');
    return (
      items: [
        RemoteSearchHit(
          sessionId: 'g-ok',
          title: '命中标题',
          scope: 'general',
          snippet: '这里是命中片段',
          updatedAt: 3000,
        ),
      ],
      nextCursor: null,
    );
  }
}
