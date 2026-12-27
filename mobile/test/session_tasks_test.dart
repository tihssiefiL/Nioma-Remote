import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/conversation_page.dart';

import 'debug_test.dart' show sampleProfile;

class _TaskSession extends DesktopSession {
  _TaskSession({this.running = false, List<RemoteSessionTaskItem>? tasks})
    : tasks =
          tasks ??
          [
            const RemoteSessionTaskItem(
              id: 't1',
              text: '读现有设置结构',
              status: 'in_progress',
              order: 0,
            ),
            const RemoteSessionTaskItem(
              id: 't2',
              text: '加开关并持久化',
              status: 'pending',
              order: 1,
            ),
            const RemoteSessionTaskItem(
              id: 't3',
              text: '运行测试',
              status: 'blocked',
              order: 2,
              blockReason: '缺少依赖',
            ),
          ],
      super(sampleProfile());

  bool running;
  List<RemoteSessionTaskItem> tasks;
  final calls = <String>[];

  @override
  bool get supportsSessionTasks => true;

  ConversationDetail _detail() => ConversationDetail({
    'session': {
      'id': 's1',
      'projectId': 'p1',
      'title': '测试会话',
      'running': running,
      'updatedAt': 1,
    },
    'cursor': 'c1',
    'turns': const [],
    'tasks': [
      for (final task in tasks)
        {
          'id': task.id,
          'text': task.text,
          'status': task.status,
          'order': task.order,
          if (task.blockReason != null) 'blockReason': task.blockReason,
        },
    ],
  });

  @override
  Future<ConversationDetail> conversation(String id) async => _detail();

  @override
  Future<ConversationDetail> watchConversation(
    ConversationDetail previous,
  ) async => previous;

  @override
  Future<RemoteSessionTaskItem> setSessionTaskStatus(
    String sessionId,
    String taskId,
    String status, {
    String? expectedStatus,
  }) async {
    calls.add('$sessionId/$taskId/$status/${expectedStatus ?? ''}');
    final index = tasks.indexWhere((task) => task.id == taskId);
    final current = tasks[index];
    final updated = RemoteSessionTaskItem(
      id: current.id,
      text: current.text,
      status: status,
      order: current.order,
      blockReason: status == 'blocked' ? current.blockReason : null,
    );
    tasks = [...tasks.sublist(0, index), updated, ...tasks.sublist(index + 1)];
    return updated;
  }
}

void main() {
  test('ConversationDetail 解析任务步骤，旧版缺省为空', () {
    final detail = ConversationDetail({
      'session': {
        'id': 's1',
        'projectId': 'p1',
        'title': '对话',
        'running': false,
      },
      'turns': const [],
      'tasks': [
        {'id': 't1', 'text': '读配置', 'status': 'in_progress', 'order': 0},
        {
          'id': 't2',
          'text': '跑测试',
          'status': 'blocked',
          'order': 1,
          'blockReason': '缺依赖',
        },
      ],
    });
    expect(detail.tasks, hasLength(2));
    expect(detail.tasks[0].text, '读配置');
    expect(detail.tasks[0].isInProgress, isTrue);
    expect(detail.tasks[1].isBlocked, isTrue);
    expect(detail.tasks[1].blockReason, '缺依赖');

    final legacy = ConversationDetail({
      'session': {
        'id': 's1',
        'projectId': 'p1',
        'title': '对话',
        'running': false,
      },
      'turns': const [],
    });
    expect(legacy.tasks, isEmpty);
  });

  test('hello 能力决定是否支持会话步骤', () {
    final hello = RemoteHelloInfo.fromJson({
      'protocolVersion': 1,
      'methods': ['hello', 'sessions/setTaskStatus'],
      'capabilities': ['session-tasks'],
    });
    expect(hello.supportsSessionTasks, isTrue);
    final old = RemoteHelloInfo.fromJson({
      'protocolVersion': 1,
      'methods': ['hello'],
    });
    expect(old.supportsSessionTasks, isFalse);
  });

  testWidgets('显示任务进度并展开步骤列表与受阻原因', (tester) async {
    final session = _TaskSession(running: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's1'),
      ),
    );
    await tester.pump();
    expect(find.text('任务进度'), findsOneWidget);
    expect(find.text('0/3'), findsOneWidget);
    expect(find.text('正在做：读现有设置结构'), findsOneWidget);
    expect(find.text('读现有设置结构'), findsNothing);

    await tester.tap(find.text('任务进度'));
    await tester.pump();
    expect(find.text('读现有设置结构'), findsOneWidget);
    expect(find.text('加开关并持久化'), findsOneWidget);
    expect(find.text('受阻：缺少依赖'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('全部完成时隐藏进度卡片', (tester) async {
    final session = _TaskSession(
      tasks: const [
        RemoteSessionTaskItem(
          id: 't1',
          text: '读配置',
          status: 'completed',
          order: 0,
        ),
        RemoteSessionTaskItem(
          id: 't2',
          text: '跑测试',
          status: 'completed',
          order: 1,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's1'),
      ),
    );
    await tester.pump();
    expect(find.text('任务进度'), findsNothing);
    expect(find.text('2/2'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('运行中步骤只读，空闲时可勾选并刷新进度', (tester) async {
    final running = _TaskSession(running: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: running, id: 's1'),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('任务进度'));
    await tester.pump();
    await tester.tap(find.text('加开关并持久化'));
    await tester.pump();
    expect(running.calls, isEmpty);
    await tester.pumpWidget(const SizedBox());

    final idle = _TaskSession();
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: idle, id: 's1'),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('任务进度'));
    await tester.pump();
    await tester.tap(find.text('加开关并持久化'));
    await tester.pump();
    await tester.pump();
    expect(idle.calls, ['s1/t2/completed/pending']);
    expect(find.text('1/3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
