import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/desktop_page.dart';
import 'package:nioma_remote/src/store.dart';

import 'debug_test.dart' show sampleProfile;

/// 记录搜索参数并按游标分页的替身。
class _SearchSession extends DesktopSession {
  _SearchSession() : super(sampleProfile());

  final calls =
      <({String query, String? scope, String? projectId, String archived, String? cursor})>[];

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
    RemoteProjectSummary(id: 'p2', name: '项目二'),
  ];

  @override
  Future<List<WorkerTask>> listTasks({String? projectId, int? limit}) async => const [];

  @override
  Future<List<RemoteInteractionEntry>> listInteractions({
    String? projectId,
    String? taskId,
    String? sessionId,
  }) async => const [];

  @override
  Future<ConversationList> conversations() async => ConversationList(
    items: [
      Conversation({
        'id': 's1',
        'projectId': 'p1',
        'scope': 'project',
        'title': '项目会话',
        'running': false,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }),
      Conversation({
        'id': 'g1',
        'projectId': '',
        'scope': 'general',
        'title': 'Chat 会话',
        'running': false,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }),
    ],
  );

  @override
  Future<ConversationDetail> conversation(String id) async => ConversationDetail({
    'session': {
      'id': id,
      'projectId': id == 'g1' ? '' : 'p1',
      'scope': id == 'g1' ? 'general' : 'project',
      'title': '会话 $id',
      'running': false,
      'updatedAt': 1,
    },
    'turns': [
      {'id': 't1', 'input': '命中问题', 'text': '命中前的回答', 'status': 'done'},
      {'id': 't2', 'input': '后来问题', 'text': '后来的回答', 'status': 'done'},
    ],
  });

  @override
  Future<ConversationDetail> watchConversation(ConversationDetail previous) async =>
      previous;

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
    calls.add((query: query, scope: scope, projectId: projectId, archived: archived, cursor: cursor));
    if (cursor == null) {
      return (
        items: [
          RemoteSearchHit(
            sessionId: 's1',
            title: '第一页命中',
            scope: scope ?? 'project',
            projectId: projectId ?? 'p1',
            turnId: 't1',
            snippet: '第一页片段',
            updatedAt: 2,
          ),
        ],
        nextCursor: '20',
      );
    }
    return (
      items: [
        RemoteSearchHit(
          sessionId: 's1',
          title: '第二页命中',
          scope: scope ?? 'project',
          projectId: projectId ?? 'p1',
          snippet: '第二页片段',
          updatedAt: 1,
        ),
      ],
      nextCursor: null,
    );
  }
}

Future<_SearchSession> _pumpDesktop(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final profile = sampleProfile();
  final repo = ProfileRepository(MemoryKeyValueStore());
  await repo.save(profile);
  final session = _SearchSession();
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
  return session;
}

Future<void> _openSearch(WidgetTester tester) async {
  await tester.tap(find.text('会话'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  await tester.tap(find.byTooltip('搜索会话'));
  await tester.pump();
}

Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField).first, query);
  await tester.pump();
  await tester.tap(find.text('搜索'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('搜索带当前项目过滤、归档范围与分页，切换 Agent/Chat 清理结果', (tester) async {
    final session = await _pumpDesktop(tester);
    await _openSearch(tester);
    // 选中项目筛选（Agent 标签）：点筛选 chip（会话列表里也有同名项目文字）
    await tester.tap(find.widgetWithText(ChoiceChip, '项目一'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await _search(tester, 'Node');
    expect(session.calls.last.query, 'Node');
    expect(session.calls.last.scope, 'project');
    expect(session.calls.last.projectId, 'p1');
    expect(session.calls.last.archived, 'active');
    expect(session.calls.last.cursor, isNull);
    expect(find.text('第一页命中'), findsOneWidget);

    // 加载更多：带上一页游标，结果追加
    await tester.tap(find.text('加载更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(session.calls.last.cursor, '20');
    expect(find.text('第二页命中'), findsOneWidget);
    expect(find.text('第一页命中'), findsOneWidget);

    // 切换归档范围：按当前关键词重新搜索（带 archived 参数）
    await tester.tap(find.text('归档'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(session.calls.last.archived, 'archived');
    expect(session.calls.last.projectId, 'p1');

    // 切换到 Chat：清理旧搜索结果并让旧请求失效（不再显示上一标签的命中）
    await tester.tap(find.text('Chat'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('第一页命中'), findsNothing);
    expect(find.text('第二页命中'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('点击命中携带轮次打开会话并高亮该轮', (tester) async {
    await _pumpDesktop(tester);
    await _openSearch(tester);
    await _search(tester, 'Node');
    await tester.tap(find.text('第一页命中'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // 打开的会话页把命中轮次高亮出来
    expect(find.byKey(const ValueKey('turn-highlight-t1')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('切换标签后旧的搜索响应返回不会覆盖新状态', (tester) async {
    final session = await _pumpDesktop(tester);
    // 后续用 session.calls 断言只发出一次搜索请求。
    await _openSearch(tester);
    await _search(tester, 'Node');
    expect(find.text('第一页命中'), findsOneWidget);
    // 切换标签：清理旧结果与查询
    await tester.tap(find.text('Chat'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('第一页命中'), findsNothing);
    expect(session.calls.length, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
