import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/desktop_page.dart';
import 'package:nioma_remote/src/store.dart';

import 'debug_test.dart' show sampleProfile;

class SessionActionsFakeSession extends DesktopSession {
  SessionActionsFakeSession() : super(sampleProfile());

  final conversationsById = <String, Map<String, dynamic>>{
    's1': {
      'id': 's1',
      'projectId': 'p1',
      'title': '检查项目配置',
      'running': false,
      // 近期活动：否则缺省归档会按 30 天规则把它归进归档组。
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    },
  };
  final projects = <RemoteProjectSummary>[
    const RemoteProjectSummary(id: 'p1', name: '项目一'),
  ];
  final calls = <String>[];
  bool unsupported = false;

  void _failIfUnsupported() {
    if (unsupported) {
      throw const RemoteApiException('REMOTE_METHOD_UNKNOWN', '未知方法');
    }
  }

  @override
  Future<RemoteProfileNames?> getProfileNames() async => null;

  @override
  Future<List<RemoteProjectSummary>> listProjects() async => List.of(projects);

  @override
  Future<List<WorkerTask>> listTasks({String? projectId, int? limit}) async =>
      const [];

  @override
  Future<List<RemoteInteractionEntry>> listInteractions({
    String? projectId,
    String? taskId,
    String? sessionId,
  }) async => const [];

  @override
  Future<ConversationList> conversations() async => ConversationList(
    items: [
      for (final item in conversationsById.values) Conversation(Map.of(item)),
    ],
  );

  @override
  Future<ConversationDetail> conversation(String id) async => ConversationDetail(
    {'session': Map.of(conversationsById[id]!), 'turns': const []},
  );

  @override
  Future<ConversationDetail> watchConversation(
    ConversationDetail previous,
  ) async => previous;

  @override
  Future<String> renameConversation(String sessionId, String title) async {
    _failIfUnsupported();
    calls.add('rename:$sessionId/$title');
    conversationsById[sessionId] = {
      ...conversationsById[sessionId]!,
      'title': title,
    };
    return title;
  }

  @override
  Future<void> setConversationStarred(String sessionId, bool starred) async {
    _failIfUnsupported();
    calls.add('star:$sessionId/$starred');
    conversationsById[sessionId] = {
      ...conversationsById[sessionId]!,
      'starred': starred,
    };
  }

  @override
  Future<void> setConversationArchived(String sessionId, bool archived) async {
    _failIfUnsupported();
    calls.add('archive:$sessionId/$archived');
    conversationsById[sessionId] = {
      ...conversationsById[sessionId]!,
      'archived': archived,
    };
  }

  @override
  Future<List<String>> removeConversation(String sessionId) async {
    _failIfUnsupported();
    calls.add('remove:$sessionId');
    conversationsById.remove(sessionId);
    return [sessionId];
  }

  @override
  Future<RemoteProjectSummary> renameProject(
    String projectId,
    String name,
  ) async {
    _failIfUnsupported();
    calls.add('project:$projectId/$name');
    final updated = RemoteProjectSummary(id: projectId, name: name);
    final index = projects.indexWhere((project) => project.id == projectId);
    if (index >= 0) projects[index] = updated;
    return updated;
  }
}

/// DesktopPage 有 3 秒轮询定时器，pumpAndSettle 会一直等下去，这里只推进固定时长。
Future<void> advance(WidgetTester tester, [int ms = 300]) async {
  await tester.pump();
  await tester.pump(Duration(milliseconds: ms));
}

Future<SessionActionsFakeSession> pumpDesktop(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final profile = sampleProfile();
  final repo = ProfileRepository(MemoryKeyValueStore());
  await repo.save(profile);
  final session = SessionActionsFakeSession();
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
  await advance(tester);
  return session;
}

Future<void> openSessionsTab(WidgetTester tester) async {
  await tester.tap(find.text('会话'));
  await advance(tester, 200);
}

Future<void> openTileMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('会话操作').first);
  await advance(tester, 250);
}

Future<void> pickMenu(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).last);
  await advance(tester, 250);
}

Future<void> saveRename(WidgetTester tester, String value) async {
  await tester.enterText(
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    ),
    value,
  );
  await tester.pump();
  await tester.tap(find.text('保存'));
  await advance(tester);
}

void main() {
  testWidgets('tile menu offers edit, star, archive and delete', (tester) async {
    await pumpDesktop(tester);
    await openSessionsTab(tester);
    await openTileMenu(tester);

    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('星标'), findsOneWidget);
    expect(find.text('归档'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await advance(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('编辑 renames the conversation and refreshes the list', (
    tester,
  ) async {
    final session = await pumpDesktop(tester);
    await openSessionsTab(tester);

    await openTileMenu(tester);
    await pickMenu(tester, '编辑');
    expect(find.text('重命名对话'), findsOneWidget);

    await saveRename(tester, '  新的对话名  ');
    expect(session.calls, ['rename:s1/新的对话名']);
    expect(find.text('新的对话名'), findsOneWidget);
    expect(find.text('检查项目配置'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('星标 marks the tile and flips the menu label', (tester) async {
    final session = await pumpDesktop(tester);
    await openSessionsTab(tester);
    // 只看行内的星标图标：菜单项自己也有星形图标。
    final tileStar = find.descendant(
      of: find.byType(ListTile),
      matching: find.byIcon(Icons.star_rounded),
    );
    expect(tileStar, findsNothing);

    await openTileMenu(tester);
    await pickMenu(tester, '星标');
    expect(session.calls, ['star:s1/true']);
    expect(tileStar, findsOneWidget);

    await openTileMenu(tester);
    expect(find.text('取消星标'), findsOneWidget);
    await pickMenu(tester, '取消星标');
    expect(session.calls, ['star:s1/true', 'star:s1/false']);
    expect(tileStar, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('归档收进底部入口，进归档视图可取消归档', (tester) async {
    final session = await pumpDesktop(tester);
    await openSessionsTab(tester);
    // 归档前：没有归档入口，行在最近列表里。
    expect(find.text('归档 · 1'), findsNothing);

    await openTileMenu(tester);
    await pickMenu(tester, '归档');
    expect(session.calls, ['archive:s1/true']);
    // 行离开最近列表，底部出现「归档 · 1」入口（与电脑端侧栏一致）。
    expect(find.text('检查项目配置'), findsNothing);
    expect(find.text('归档 · 1'), findsOneWidget);

    // 进归档视图：带返回入口，归档的会话显示在里面。
    await tester.tap(find.text('归档 · 1'));
    await advance(tester);
    expect(find.text('返回'), findsOneWidget);
    expect(find.text('检查项目配置'), findsOneWidget);

    // 归档视图里的菜单是「取消归档」；取消后归档视图变空，返回能看到它。
    await openTileMenu(tester);
    expect(find.text('取消归档'), findsOneWidget);
    await pickMenu(tester, '取消归档');
    expect(session.calls, ['archive:s1/true', 'archive:s1/false']);
    expect(find.text('归档里还没有会话。'), findsOneWidget);

    await tester.tap(find.text('返回'));
    await advance(tester);
    expect(find.text('检查项目配置'), findsOneWidget);
    expect(find.text('归档 · 1'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('删除 asks for confirmation before removing the conversation', (
    tester,
  ) async {
    final session = await pumpDesktop(tester);
    await openSessionsTab(tester);

    await openTileMenu(tester);
    await pickMenu(tester, '删除');
    expect(find.text('删除对话？'), findsOneWidget);

    // 先取消：什么都不删。
    await tester.tap(find.text('取消'));
    await advance(tester);
    expect(session.calls, isEmpty);
    expect(find.text('检查项目配置'), findsOneWidget);

    await openTileMenu(tester);
    await pickMenu(tester, '删除');
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await advance(tester);
    expect(session.calls, ['remove:s1']);
    expect(find.text('检查项目配置'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('renaming the selected project from the filter row updates the chips', (
    tester,
  ) async {
    final session = await pumpDesktop(tester);
    await openSessionsTab(tester);
    // 未选中项目时没有改名入口：改名对象必须明确。
    expect(find.byTooltip('重命名项目'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, '项目一'));
    await advance(tester, 200);
    expect(find.byTooltip('重命名项目'), findsOneWidget);

    await tester.tap(find.byTooltip('重命名项目'));
    await advance(tester);
    expect(find.text('重命名项目'), findsWidgets);

    await saveRename(tester, '新项目名');
    expect(session.calls, ['project:p1/新项目名']);
    expect(find.widgetWithText(ChoiceChip, '新项目名'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('old desktop without the RPCs shows an upgrade hint', (
    tester,
  ) async {
    final session = SessionActionsFakeSession()..unsupported = true;
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final profile = sampleProfile();
    final repo = ProfileRepository(MemoryKeyValueStore());
    await repo.save(profile);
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
    await advance(tester);
    await openSessionsTab(tester);

    await openTileMenu(tester);
    await pickMenu(tester, '编辑');
    await saveRename(tester, '改不动的名字');
    expect(find.text('电脑端版本不支持修改名称，请更新电脑端后再试'), findsOneWidget);

    // 前一个 SnackBar 还在显示，下一个会排在后面：先等它退场。
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 300));

    await openTileMenu(tester);
    await pickMenu(tester, '删除');
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await advance(tester);
    expect(find.text('电脑端版本不支持该操作，请更新电脑端后再试'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
