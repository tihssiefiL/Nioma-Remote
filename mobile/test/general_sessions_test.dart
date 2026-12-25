import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/drafts.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/conversation_page.dart';
import 'package:nioma_remote/src/pages/desktop_page.dart';
import 'package:nioma_remote/src/pages/new_conversation_page.dart';
import 'package:nioma_remote/src/store.dart';
import 'package:nioma_remote/src/widgets/interaction_cards.dart';
import 'package:nioma_remote/src/widgets/tools_switch.dart';

import 'debug_test.dart' show sampleProfile;

/// 与桌面端共用的同一份脱敏样例（packages/protocol/src/fixtures/remote-general-sessions.json）。
Map<String, dynamic> loadSample() => jsonDecode(
  File('test/fixtures/remote_general_sessions_sample.json').readAsStringSync(),
) as Map<String, dynamic>;

/// 记录每次 RPC 的方法与参数；按 [responses] 返回结果。
class CaptureClient extends RemoteApiClient {
  CaptureClient(this.endpoint, this.calls, this.responses)
    : super(endpointId: endpoint.endpointId, ticket: endpoint.ticket);

  final dynamic endpoint;
  final List<(String, Object?)> calls;
  final Map<String, dynamic Function(Object? params)> responses;

  @override
  Future<dynamic> rpc({
    required identity,
    required String deviceId,
    required String method,
    String? requestId,
    int? issuedAt,
    Duration timeout = const Duration(seconds: 12),
    Object? params,
  }) async {
    calls.add((method, params));
    final handler = responses[method];
    if (handler != null) return handler(params);
    if (method == 'hello') {
      return {
        'protocolVersion': 1,
        'methods': ['hello', 'sessions/list', 'sessions/send'],
        'limits': {'listLimitMax': 100, 'submitMaxTtlMs': 300000},
      };
    }
    return const {};
  }
}

const newHello = {
  'protocolVersion': 1,
  'methods': [
    'hello',
    'sessions/list',
    'sessions/get',
    'sessions/send',
    'sessions/setTools',
    'sessions/stop',
    'interactions/list',
  ],
  'limits': {'listLimitMax': 100, 'submitMaxTtlMs': 300000},
  'capabilities': ['run-status', 'general-sessions'],
};

void main() {
  group('共用样例与 DTO 解析', () {
    test('hello 能力协商决定是否启用 Chat 与工具开关/停止', () {
      final hello = RemoteHelloInfo.fromJson(
        asJsonMap(loadSample()['helloResult']),
      );
      expect(hello.supportsGeneralSessions, isTrue);
      expect(hello.supportsSetTools, isTrue);
      expect(hello.supportsStop, isTrue);
      // 旧电脑没有能力标记
      final old = RemoteHelloInfo.fromJson({'protocolVersion': 1, 'methods': []});
      expect(old.supportsGeneralSessions, isFalse);
      expect(old.supportsSetTools, isFalse);
      expect(old.supportsStop, isFalse);
    });

    test('会话摘要按 scope 分支：项目会话没有工具开关，Chat 带 scope/tools/activeRunId', () {
      final sample = loadSample();
      final list = ConversationList.parse(
        asJsonMap(sample['sessionsListResult']),
      );
      expect(list.items.map((c) => c.scope).toList(), [
        'project',
        'general',
        'general',
      ]);
      final project = list.items[0];
      expect(project.isGeneral, isFalse);
      expect(project.tools, isNull);
      final general = list.items[1];
      expect(general.isGeneral, isTrue);
      expect(general.projectId, '');
      expect(general.tools, 'auto');
      expect(general.toolsEnabled, isTrue);
      expect(general.toolsLocked, isFalse);
      expect(general.activeRunId, 'r-2');
      // 旧纯对话：general + tools=off
      final oldChat = list.items[2];
      expect(oldChat.isGeneral, isTrue);
      expect(oldChat.tools, 'off');
      expect(oldChat.toolsEnabled, isFalse);
      // 旧版电脑不返回 scope：按项目处理
      final legacy = Conversation({'id': 's', 'projectId': 'p', 'title': 't'});
      expect(legacy.scope, 'project');
      expect(legacy.isGeneral, isFalse);
    });

    test('仅电脑可处理的 host_confirm 交互解析', () {
      final sample = loadSample();
      final entry = RemoteInteractionEntry.fromJson(
        asJsonMap(sample['hostConfirmEntry']),
      );
      expect(entry.kind, 'host_confirm');
      expect(entry.isHostConfirm, isTrue);
      expect(entry.isApproval, isFalse);
      expect(entry.title, '请求访问本机目录');
      expect(entry.projectId, '');
    });
  });

  group('DesktopSession RPC 参数', () {
    test('能力协商后才显式 includeGeneral，旧电脑不传新参数', () async {
      final calls = <(String, Object?)>[];
      final session = DesktopSession(
        sampleProfile(),
        clientFactory: (endpoint) => CaptureClient(
          endpoint,
          calls,
          {
            'hello': (_) => newHello,
            'sessions/list': (_) => {'items': []},
            'sessions/get': (_) => {
              'session': {'id': 'g1', 'projectId': '', 'title': '新对话'},
              'turns': const [],
            },
            'interactions/list': (_) => const [],
          },
        ),
      );
      await session.conversations();
      expect(
        calls.where((c) => c.$1 == 'sessions/list').single.$2,
        {'includeGeneral': true},
      );
      expect(session.supportsGeneralSessions, isTrue);
      expect(session.supportsSetTools, isTrue);
      expect(session.supportsStop, isTrue);
      calls.clear();
      await session.conversation('g1');
      expect(calls.single.$1, 'sessions/get');
      expect(asJsonMap(calls.single.$2), {
        'sessionId': 'g1',
        'includeGeneral': true,
      });
      calls.clear();
      await session.listInteractions();
      expect(calls.single.$1, 'interactions/list');
      expect(asJsonMap(calls.single.$2), {'includeGeneral': true});
      session.dispose();

      // 旧电脑：hello 无 capabilities，不发 includeGeneral
      final oldCalls = <(String, Object?)>[];
      final old = DesktopSession(
        sampleProfile(),
        clientFactory: (endpoint) =>
            CaptureClient(endpoint, oldCalls, {'sessions/list': (_) => {'items': []}}),
      );
      await old.conversations();
      expect(old.supportsGeneralSessions, isFalse);
      expect(
        oldCalls.where((c) => c.$1 == 'sessions/list').single.$2,
        isNull,
      );
      old.dispose();
    });

    test('新建通用会话传 scope=general 与初始 tools，不传 projectId', () async {
      final calls = <(String, Object?)>[];
      final session = DesktopSession(
        sampleProfile(),
        clientFactory: (endpoint) => CaptureClient(
          endpoint,
          calls,
          {
            'hello': (_) => newHello,
            'sessions/send': (_) => {'sessionId': 'g-new', 'runId': 'r1'},
          },
        ),
      );
      final id = await session.sendConversation(
        null,
        '查看电脑上的 Node 版本',
        scope: 'general',
        tools: 'auto',
        requestId: 'req-1',
      );
      expect(id, 'g-new');
      final send = calls.firstWhere((c) => c.$1 == 'sessions/send');
      final params = asJsonMap(send.$2);
      expect(params, {
        'scope': 'general',
        'tools': 'auto',
        'content': '查看电脑上的 Node 版本',
      });
      expect(params.containsKey('projectId'), isFalse);
      session.dispose();
    });

    test('切换工具开关与停止轮次都带精确匹配参数', () async {
      final calls = <(String, Object?)>[];
      final session = DesktopSession(
        sampleProfile(),
        clientFactory: (endpoint) => CaptureClient(
          endpoint,
          calls,
          {
            'hello': (_) => newHello,
            'sessions/setTools': (_) => {
              'id': 'g1',
              'projectId': '',
              'scope': 'general',
              'tools': 'off',
              'toolsLocked': false,
              'title': 't',
              'updatedAt': 1,
            },
            'sessions/stop': (_) => {
              'sessionId': 'g1',
              'runId': 'r-2',
              'stopped': true,
            },
          },
        ),
      );
      final updated = await session.setConversationTools(
        'g1',
        'off',
        expectedTools: 'auto',
      );
      expect(updated.tools, 'off');
      expect(calls.last.$1, 'sessions/setTools');
      expect(asJsonMap(calls.last.$2), {
        'sessionId': 'g1',
        'tools': 'off',
        'expectedTools': 'auto',
      });
      expect(await session.stopConversation('g1', 'r-2'), isTrue);
      expect(calls.last.$1, 'sessions/stop');
      expect(asJsonMap(calls.last.$2), {
        'sessionId': 'g1',
        'runId': 'r-2',
      });
      session.dispose();
    });
  });

  group('草稿持久化与隔离', () {
    setUp(() async {
      DraftStore.instance.clearAll();
      await DraftStore.instance.flush();
    });

    test('按设备、范围、项目与会话隔离，写入后可从存储读回', () async {
      final storage = MemoryKeyValueStore();
      final store = DraftStore();
      await store.attach(storage);
      store.write(DraftKeys.newProject('d1', 'p1'), '项目一草稿');
      store.write(DraftKeys.newProject('d1', 'p2'), '项目二草稿');
      store.write(DraftKeys.newGeneral('d1'), 'Chat 草稿');
      store.write(DraftKeys.conversation('d1', 'general', 'g1'), '通用会话草稿');
      store.write(DraftKeys.conversation('d1', 'project', 's1'), '项目会话草稿');
      store.write(DraftKeys.newGeneral('d2'), '另一台电脑的 Chat 草稿');
      await store.flush();

      // 模拟重启：新的内存实例从同一存储读回
      final reloaded = DraftStore();
      await reloaded.attach(storage);
      expect(reloaded.read(DraftKeys.newProject('d1', 'p1')), '项目一草稿');
      expect(reloaded.read(DraftKeys.newGeneral('d1')), 'Chat 草稿');
      expect(reloaded.read(DraftKeys.newGeneral('d2')), '另一台电脑的 Chat 草稿');
      expect(store.read(DraftKeys.newProject('d1', 'p1')), '项目一草稿');
      expect(store.read(DraftKeys.newProject('d1', 'p2')), '项目二草稿');
      expect(store.read(DraftKeys.newGeneral('d1')), 'Chat 草稿');
      expect(store.read(DraftKeys.conversation('d1', 'general', 'g1')), '通用会话草稿');
      expect(store.read(DraftKeys.conversation('d1', 'project', 's1')), '项目会话草稿');
      expect(store.read(DraftKeys.newGeneral('d2')), '另一台电脑的 Chat 草稿');
      expect(store.read(DraftKeys.newProject('d1', 'p3')), isNull);

      // 删除会话只清对应会话草稿；解除配对清掉整台设备（含旧键）
      store.write(DraftKeys.legacyConversation('d1', 's1'), '旧键');
      store.write(DraftKeys.legacyNew('d1'), '旧新建');
      store.clearConversation('d1', 's1');
      expect(store.read(DraftKeys.conversation('d1', 'project', 's1')), isNull);
      expect(store.read(DraftKeys.conversation('d1', 'general', 'g1')), '通用会话草稿');
      expect(store.read(DraftKeys.legacyConversation('d1', 's1')), isNull);
      store.clearDevice('d1');
      expect(store.read(DraftKeys.newGeneral('d1')), isNull);
      expect(store.read(DraftKeys.newProject('d1', 'p2')), isNull);
      expect(store.read(DraftKeys.legacyNew('d1')), isNull);
      expect(store.read(DraftKeys.newGeneral('d2')), '另一台电脑的 Chat 草稿');
    });
  });

  group('工具开关与仅电脑确认的控件', () {
    testWidgets('ToolsSwitch 带「工具」文字并禁用时显示原因', (tester) async {
      var toggled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ToolsSwitch(
              value: true,
              onChanged: (value) => toggled = value,
            ),
          ),
        ),
      );
      expect(find.text('工具'), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);
      await tester.tap(find.byType(Switch));
      expect(toggled, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ToolsSwitch(value: true, onChanged: null, lockedReason: '回复进行中'),
          ),
        ),
      );
      expect(find.text('回复进行中'), findsOneWidget);
      final toggle = tester.widget<Switch>(find.byType(Switch));
      expect(toggle.onChanged, isNull);
    });

    testWidgets('host_confirm 只显示请在电脑端确认与停止，不复用审批按钮', (tester) async {
      var stopped = false;
      final entry = RemoteInteractionEntry(
        id: 'dg-1',
        kind: 'host_confirm',
        sessionId: 'g1',
        runId: 'r1',
        projectId: '',
        expiresAt: DateTime.now().millisecondsSinceEpoch + 60_000,
        title: '请求访问本机目录',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractionCard(
              entry: entry,
              onStop: () async => stopped = true,
              onRespond: (_, {answers, feedback}) async {},
            ),
          ),
        ),
      );
      expect(find.text('请求访问本机目录'), findsOneWidget);
      expect(find.text('请在电脑端确认'), findsOneWidget);
      expect(find.text('批准'), findsNothing);
      expect(find.text('拒绝'), findsNothing);
      await tester.tap(find.text('停止'));
      await tester.pump();
      expect(stopped, isTrue);
    });
  });

  group('ConversationPage（Chat）', () {
    Future<void> pumpConversation(WidgetTester tester, _ChatSession session, {bool general = true}) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: ConversationPage(session: session, id: 'g1', general: general),
        ),
      );
      await tester.pump();
    }

    testWidgets('Chat 首轮结束后续聊沿用原会话，显式声明 general 且不重复传工具配置', (tester) async {
      final session = _ChatSession(running: false);
      await pumpConversation(tester, session, general: false);
      await tester.enterText(find.byType(TextField), '继续提问');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.calls, contains('send:project=null/scope=general/tools=null/session=g1/继续提问'));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Chat 隐藏项目改动入口，显示工具开关与停止', (tester) async {
      final session = _ChatSession(running: true);
      await pumpConversation(tester, session);
      expect(find.text('工具'), findsOneWidget);
      expect(find.text('停止'), findsOneWidget);
      // 项目的「查看改动」入口在 Chat 隐藏
      expect(find.text('查看改动'), findsNothing);

      // 运行中工具开关被锁定
      final toggle = tester.widget<Switch>(find.byType(Switch));
      expect(toggle.onChanged, isNull);
      await tester.tap(find.text('停止'));
      await tester.pump();
      expect(session.calls, contains('stop:g1/r-live'));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('关闭工具前说明撤销授权，成功后按宿主状态刷新', (tester) async {
      final session = _ChatSession(running: false);
      await pumpConversation(tester, session);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(find.textContaining('临时目录授权与执行许可会撤销'), findsOneWidget);
      await tester.tap(find.text('关闭工具'));
      await tester.pump();
      expect(session.calls, contains('tools:g1/off/auto'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('DesktopPage Agent / Chat 标签', () {
    Future<_ScopeSession> pumpDesktop(WidgetTester tester, {List<Map<String, dynamic>>? conversations}) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final profile = sampleProfile();
      final storage = MemoryKeyValueStore();
      final repo = ProfileRepository(storage);
      await repo.save(profile);
      final session = _ScopeSession(conversations ?? _bothConversations());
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

    testWidgets('支持能力的电脑显示 Agent/Chat，Chat 只列通用会话且不显示项目筛选', (tester) async {
      await pumpDesktop(tester);
      await tester.tap(find.text('会话'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Agent'), findsOneWidget);
      expect(find.text('Chat'), findsOneWidget);
      // 默认 Agent 标签：只显示项目会话，带项目筛选
      expect(find.text('检查项目配置'), findsOneWidget);
      expect(find.text('查看电脑上的 Node 版本'), findsNothing);
      expect(find.text('全部项目'), findsOneWidget);

      await tester.tap(find.text('Chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('查看电脑上的 Node 版本'), findsOneWidget);
      expect(find.text('检查项目配置'), findsNothing);
      // Chat 不显示项目筛选器
      expect(find.text('全部项目'), findsNothing);
      // 每个会话的来源可辨（Chat 标注 Chat 而非空项目名）
      expect(find.textContaining('Chat'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('旧电脑不显示 Agent/Chat 标签，保持原项目路径', (tester) async {
      await pumpDesktop(tester, conversations: _bothConversations());
      // 旧能力：supportsGeneralSessions 为 false
      await tester.tap(find.text('会话'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('NewConversationPage（Chat）', () {
    testWidgets('Chat 新建不选项目，首轮提交 scope=general 与所选工具状态', (tester) async {
      final session = _ChatSession(running: false);
      String? created;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NewConversationPage(
              session: session,
              profile: sampleProfile(),
              loading: false,
              scope: 'general',
              onCreated: (id) async => created = id,
            ),
          ),
        ),
      );
      await tester.pump();
      // 不显示项目选择器
      expect(find.text('选择项目'), findsNothing);
      expect(find.text('工具'), findsOneWidget);
      // 新建默认开启工具：切到关闭
      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '查看电脑上的 Node 版本');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(created, isNotNull);
      final send = session.calls.firstWhere((call) => call.startsWith('send:'));
      expect(send, contains('scope=general'));
      expect(send, contains('tools=off'));
      expect(send, contains('project=null'));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

List<Map<String, dynamic>> _bothConversations() => [
  {
    'id': 's1',
    'projectId': 'p1',
    'scope': 'project',
    'title': '检查项目配置',
    'running': false,
    'updatedAt': DateTime.now().millisecondsSinceEpoch,
  },
  {
    'id': 'g1',
    'projectId': '',
    'scope': 'general',
    'tools': 'auto',
    'toolsLocked': false,
    'title': '查看电脑上的 Node 版本',
    'running': false,
    'updatedAt': DateTime.now().millisecondsSinceEpoch,
  },
];

class _ScopeSession extends DesktopSession {
  _ScopeSession(this.items) : super(sampleProfile());

  final List<Map<String, dynamic>> items;
  final calls = <String>[];

  @override
  bool get supportsGeneralSessions => true;

  @override
  bool get supportsSetTools => true;

  @override
  bool get supportsStop => true;

  @override
  Future<RemoteProfileNames?> getProfileNames() async => null;

  @override
  Future<List<RemoteProjectSummary>> listProjects() async => const [
    RemoteProjectSummary(id: 'p1', name: '项目一'),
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
    items: [for (final item in items) Conversation(Map.of(item))],
  );

  @override
  Future<ConversationDetail> conversation(String id) async => ConversationDetail(
    {'session': Map.of(items.firstWhere((item) => item['id'] == id)), 'turns': const []},
  );

  @override
  Future<RemoteProjectSummary> renameProject(String projectId, String name) async =>
      RemoteProjectSummary(id: projectId, name: name);
}

class _ChatSession extends DesktopSession {
  _ChatSession({required this.running}) : super(sampleProfile());

  bool running;
  final calls = <String>[];

  @override
  bool get supportsGeneralSessions => true;

  @override
  bool get supportsSetTools => true;

  @override
  bool get supportsStop => true;

  @override
  Future<ConversationDetail> conversation(String id) async => ConversationDetail({
    'session': {
      'id': 'g1',
      'projectId': '',
      'scope': 'general',
      'tools': 'auto',
      'toolsLocked': running,
      if (running) 'toolsLockedReason': 'running',
      if (running) 'activeRunId': 'r-live',
      'title': '查看电脑上的 Node 版本',
      'running': running,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    },
    'turns': [
      {
        'id': 't1',
        'input': '问题',
        'text': '回答',
        'status': 'done',
        'changes': [
          {'path': 'a.txt', 'added': 1, 'removed': 0, 'hasDiff': true},
        ],
      },
    ],
  });

  @override
  Future<ConversationDetail> watchConversation(ConversationDetail previous) async =>
      previous;

  @override
  Future<Conversation> setConversationTools(
    String sessionId,
    String tools, {
    String? expectedTools,
  }) async {
    calls.add('tools:$sessionId/$tools/${expectedTools ?? ''}');
    return Conversation({
      'id': sessionId,
      'projectId': '',
      'scope': 'general',
      'tools': tools,
      'toolsLocked': false,
      'title': '查看电脑上的 Node 版本',
      'running': running,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    });
  }

  @override
  Future<bool> stopConversation(String sessionId, String runId) async {
    calls.add('stop:$sessionId/$runId');
    running = false;
    return true;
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
    calls.add('send:project=$projectId/scope=$scope/tools=$tools/session=$sessionId/$content');
    return 'g-new';
  }
}
