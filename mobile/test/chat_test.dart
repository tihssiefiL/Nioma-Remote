import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/new_conversation_page.dart';
import 'package:nioma_remote/src/pages/task_detail_page.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/format.dart';
import 'package:nioma_remote/src/notifications.dart';
import 'package:nioma_remote/src/pages/conversation_page.dart';
import 'package:nioma_remote/src/store.dart';
import 'package:nioma_remote/src/pages/home_page.dart';
import 'package:nioma_remote/src/pages/desktop_page.dart';
import 'debug_test.dart' show sampleProfile;

class FakeSession extends DesktopSession {
  FakeSession() : super(sampleProfile());
  bool removed = false;
  @override
  Future<RemoteProfileNames?> getProfileNames() async => null;
  final summary = {
    'id': 's1',
    'projectId': 'p1',
    'title': '测试会话',
    'running': false,
  };
  @override
  Future<ConversationDetail> conversation(String id) async {
    if (removed) {
      throw const RemoteApiException('REMOTE_SESSION_UNAVAILABLE', '不可访问');
    }
    return ConversationDetail({
      'session': summary,
      'turns': [
        {'input': '问题一', 'text': '回复一', 'status': 'done'},
        {'input': '问题二', 'text': '回复二', 'status': 'done'},
      ],
    });
  }

  @override
  Future<String> sendConversation(
    String? projectId,
    String content, {
    String? sessionId,
    String? scope,
    String? tools,
    String? channelId,
    String? modelId,
    List<String> attachmentIds = const <String>[],
    String? draftId,
    String? requestId,
  }) async {
    submitted = '$projectId/$sessionId/$content';
    lastScope = scope;
    lastTools = tools;
    return sessionId ?? 'new';
  }

  String? lastScope;
  String? lastTools;

  String? submitted;
  final task = WorkerTask.fromJson({
    'id': 't',
    'projectId': 'p1',
    'status': 'completed',
    'input': {'title': '标题', 'description': '旧消息', 'mode': 'readonly'},
  });
  @override
  Future<WorkerTask> getTask(String taskId) async {
    if (removed) throw const RemoteApiException('WORKER_TASK_NOT_FOUND', '已删除');
    return task;
  }

  @override
  Future<WorkerTask> submitTask({
    required String requestId,
    required String projectId,
    required String title,
    required String description,
    List<String> acceptanceCriteria = const [],
    String mode = 'readonly',
    required int expiresAt,
  }) async {
    submitted = '$projectId/$mode/$title/$description';
    return task;
  }
}

class LiveSession extends FakeSession {
  String? decisionTarget;
  @override
  Future<ConversationDetail> conversation(String id) async =>
      ConversationDetail({
        'session': {...summary, 'running': true},
        'cursor': 'first',
        'turns': [
          {
            'id': 'run-1',
            'input': '检查项目',
            'text': '',
            'status': 'running',
            'thinking': '先看配置',
            'phase': 'thinking',
          },
        ],
      });
  @override
  Future<ConversationDetail> watchConversation(
    ConversationDetail previous,
  ) async {
    if (previous.cursor == 'second') return previous;
    return ConversationDetail({
      'session': {...summary, 'running': true},
      'cursor': 'second',
      'update': {
        'id': 'run-1',
        'status': 'running',
        'phase': 'waiting_approval',
        'text': '准备执行',
        'thinking': '先看配置',
        'steps': [
          {'name': 'bash', 'status': 'running'},
        ],
      },
      'interactions': [
        {
          'id': 'a1',
          'kind': 'approval',
          'sessionId': 's1',
          'runId': 'run-1',
          'projectId': 'p1',
          'ruleId': 'rm-recursive',
          'ruleTitle': '确认操作',
          'command': 'rm -rf build',
          'cwd': '/tmp/p1',
          'risk': 'normal',
          'canApprove': true,
          'canReject': true,
          'requiresLongPress': false,
          'note': '普通风险操作',
          'preview': <String>[],
          'expiresAt': DateTime.now().millisecondsSinceEpoch + 60000,
        },
      ],
    }, previous: previous);
  }

  @override
  Future<RemoteInteractionRespondResult> respondInteraction({
    required String interactionId,
    required String kind,
    String? sessionId,
    String? decision,
    List<List<String>>? answers,
    String? feedback,
  }) async {
    decisionTarget = '$sessionId/$interactionId/$decision';
    return RemoteInteractionRespondResult(
      interactionId: interactionId,
      kind: kind,
      decision: decision,
      accepted: true,
    );
  }
}

class IdleHistorySession extends FakeSession {
  int snapshots = 0;
  int watches = 0;

  @override
  Future<ConversationDetail> conversation(String id) async {
    snapshots++;
    return ConversationDetail({
      'session': summary,
      'cursor': 'idle',
      'turns': [
        {
          'input': '问题',
          'text': List.generate(80, (i) => '段落 $i').join('\n\n'),
          'status': 'done',
        },
      ],
    });
  }

  @override
  Future<ConversationDetail> watchConversation(
    ConversationDetail previous,
  ) async {
    watches++;
    return previous;
  }
}

class StampedSession extends FakeSession {
  static const stamp = 1766551200000;

  @override
  Future<ConversationDetail> conversation(String id) async =>
      ConversationDetail({
        'session': summary,
        'turns': [
          {
            'id': 'r1',
            'input': '问题一',
            'text': '回复一',
            'status': 'done',
            'startedAt': stamp,
          },
        ],
      });
}

void main() {
  testWidgets('用户消息与回复都标注发送时间', (tester) async {
    final session = StampedSession();
    await tester.pumpWidget(
      MaterialApp(home: ConversationPage(session: session, id: 's1')),
    );
    await tester.pump();
    const stamp = StampedSession.stamp;
    // 一条用户气泡 + 一条回复，各自标一次同一轮的发送时间。
    expect(find.text(formatMessageTime(stamp)), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('空闲长回复使用游标并共享选择区域', (tester) async {
    final session = IdleHistorySession();
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's1'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(session.snapshots, 1);
    expect(session.watches, 1);
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SelectionArea),
        matching: find.byType(EditableText),
      ),
      findsNothing,
    );
    expect(find.text('段落 79', findRichText: true), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'live updates replace a single turn and bind approval to the current session',
    (tester) async {
      final session = LiveSession();
      await tester.pumpWidget(
        MaterialApp(
          home: ConversationPage(session: session, id: 's1'),
        ),
      );
      await tester.pump();
      expect(find.text('先看配置'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.text('检查项目'), findsOneWidget);
      expect(find.text('bash'), findsWidgets);
      expect(find.text('确认操作'), findsOneWidget);
      await tester.ensureVisible(find.text('拒绝'));
      await tester.tap(find.text('拒绝'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('拒绝'),
        ),
      );
      await tester.pumpAndSettle();
      expect(session.decisionTarget, 's1/a1/deny');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'returning from settings loads the newly paired desktop without restarting',
    (tester) async {
      final repo = ProfileRepository(MemoryKeyValueStore());
      await tester.pumpWidget(MaterialApp(home: HomePage(repository: repo)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('前往设置'));
      await tester.pumpAndSettle();
      await repo.save(sampleProfile());
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(DesktopPage), findsOneWidget);
      expect(find.text('前往设置'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'desktop history is paired by turn and follow-up retains session',
    (tester) async {
      final session = FakeSession();
      await tester.pumpWidget(
        MaterialApp(
          home: ConversationPage(session: session, id: 's1'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('问题一'), findsOneWidget);
      expect(find.text('回复二', findRichText: true), findsOneWidget);
      await tester.enterText(find.byType(TextField), '继续');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(session.submitted, 'p1/s1/继续');
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'notification baseline skips history and keeps only event identifiers',
    () async {
      final session = FakeSession();
      final store = MemoryKeyValueStore();
      await store.write('notification_enabled', '1');
      final chats = ConversationList(
        items: [
          Conversation({...session.summary, 'lastRunId': 'r1'}),
        ],
      );
      await notifyUpdates(store, 'device', [session.task], [], chats);
      await notifyUpdates(store, 'device', [session.task], [], chats);
      final seen = await store.read('notify_seen_device');
      expect(seen, contains('r1'));
      expect(seen, isNot(contains('测试会话')));
      final next = ConversationList(
        items: [
          Conversation({
            ...session.summary,
            'lastRunId': 'r2',
            'pendingInteractionId': 'ask',
          }),
        ],
      );
      expect(
        notificationKeys(
          [],
          [],
          next,
        ).difference(notificationKeys([], [], chats)),
        hasLength(2),
      );
    },
  );

  test(
    'foreground updates record seen events without posting notifications',
    () async {
      final session = FakeSession();
      final store = MemoryKeyValueStore();
      await store.write('notification_enabled', '1');
      TestWidgetsFlutterBinding.ensureInitialized();
      // 测试环境没有走插件注册，手动挂上 Android 平台实现，让 initialize/show 走到 mock 通道。
      FlutterLocalNotificationsPlatform.instance =
          AndroidFlutterLocalNotificationsPlugin();
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      ConversationList chats(String runId) => ConversationList(
        items: [
          Conversation({...session.summary, 'lastRunId': runId}),
        ],
      );

      await notifyUpdates(store, 'device', [], [], chats('r1'));
      expect(calls, isNot(contains('show')));

      await notifyUpdates(
        store,
        'device',
        [],
        [],
        chats('r2'),
        foreground: true,
      );
      expect(calls, isNot(contains('show')));
      expect(await store.read('notify_seen_device'), contains('s:s1:r2'));

      await notifyUpdates(store, 'device', [], [], chats('r3'));
      expect(calls.where((method) => method == 'show'), hasLength(1));
      expect(await store.read('notify_seen_device'), contains('s:s1:r3'));
    },
  );

  Widget home(
    FakeSession session, {
    bool loading = false,
    List<RemoteProjectSummary>? projects,
    Future<void> Function(String)? onCreated,
  }) => MaterialApp(
    home: Scaffold(
      body: NewConversationPage(
        session: session,
        profile: session.profile.copyWith(projects: projects),
        loading: loading,
        onCreated: onCreated ?? (id) async {},
      ),
    ),
  );

  testWidgets(
    'single project opens a desktop conversation without task choices',
    (tester) async {
      final session = FakeSession();
      String? opened;
      await tester.pumpWidget(
        home(
          session,
          onCreated: (id) async {
            opened = id;
          },
        ),
      );
      for (final label in ['只读', '写任务', '桌面对话']) {
        expect(find.text(label), findsNothing);
      }
      expect(find.byType(DropdownButton<String>), findsNothing);
      await tester.enterText(find.byType(TextField), '修改标题');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(session.submitted, 'p1/null/修改标题');
      expect(opened, 'new');
    },
  );

  testWidgets('sending waits until the desktop connection is ready', (
    tester,
  ) async {
    final session = FakeSession();
    await tester.pumpWidget(home(session, loading: true));
    expect(find.text('正在连接电脑…'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '继续');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    expect(session.submitted, isNull);
    await tester.pumpWidget(home(session));
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(session.submitted, 'p1/null/继续');
  });

  testWidgets('project removal does not redirect an unsent draft', (
    tester,
  ) async {
    final session = FakeSession();
    await tester.pumpWidget(home(session));
    await tester.enterText(find.byType(TextField), '保留草稿');
    await tester.pumpWidget(
      home(
        session,
        projects: const [RemoteProjectSummary(id: 'p2', name: '项目二')],
      ),
    );
    await tester.tap(find.byTooltip('发送'));
    expect(session.submitted, isNull);
    expect(find.text('保留草稿'), findsOneWidget);
    expect(find.text('选择项目'), findsOneWidget);
  });

  testWidgets('deleted completed conversation closes on next refresh', (
    tester,
  ) async {
    final session = FakeSession();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => TaskDetailPage(
                    profile: session.profile,
                    session: session,
                    taskId: 't',
                  ),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('旧消息'), findsOneWidget);
    session.removed = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(find.text('旧消息'), findsNothing);
  });
}
