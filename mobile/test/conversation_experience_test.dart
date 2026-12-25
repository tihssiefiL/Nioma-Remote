import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/drafts.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/conversation_page.dart';

import 'debug_test.dart' show sampleProfile;

const _modelA = RemoteModelOption(
  channelId: 'ch-1',
  channelLabel: '渠道甲',
  provider: 'openai',
  modelId: 'gpt-x',
  label: 'gpt-x',
);
const _modelB = RemoteModelOption(
  channelId: 'ch-2',
  channelLabel: '渠道乙',
  provider: 'deepseek',
  modelId: 'gpt-x',
  label: 'gpt-x',
);
const _modelOff = RemoteModelOption(
  channelId: 'ch-3',
  channelLabel: '停用渠道',
  provider: 'openai',
  modelId: 'm-off',
  label: 'm-off',
  available: false,
);

/// 模型选择与运行中追加的会话替身。
class _ExperienceSession extends DesktopSession {
  _ExperienceSession({this.running = false, this.enqueueError, this.enqueueStatus = 'queued'})
    : super(sampleProfile());

  bool running;
  final String? enqueueError;
  final String enqueueStatus;
  final calls = <String>[];
  String? lastChannelId;
  String? lastModelId;

  @override
  bool get supportsGeneralSessions => true;

  @override
  bool get supportsSetTools => true;

  @override
  bool get supportsStop => true;

  @override
  bool get supportsModelSelect => true;

  @override
  bool get supportsEnqueue => true;

  @override
  Future<List<RemoteModelOption>> listModels() async => const [
    _modelA,
    _modelB,
    _modelOff,
  ];

  @override
  Future<Conversation> setConversationModel(
    String sessionId,
    String channelId,
    String modelId, {
    String? expectedChannelId,
    String? expectedModelId,
  }) async {
    calls.add('model:$sessionId/$channelId/$modelId/${expectedChannelId ?? ''}/${expectedModelId ?? ''}');
    lastChannelId = channelId;
    lastModelId = modelId;
    return Conversation({
      'id': sessionId,
      'projectId': '',
      'scope': 'general',
      'tools': 'auto',
      'channelId': channelId,
      'modelId': modelId,
      'title': 'Chat',
      'running': running,
      'updatedAt': 1,
    });
  }

  @override
  Future<({String queueId, int position, String status})> enqueueConversation(
    String sessionId,
    String runId,
    String content, {
    required String requestId,
  }) async {
    calls.add('enqueue:$sessionId/$runId/$content');
    if (enqueueError != null) {
      throw RemoteApiException(enqueueError!, '失败');
    }
    return (
      queueId: 'q-1',
      position: enqueueStatus == 'queued' ? 1 : 0,
      status: enqueueStatus,
    );
  }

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
      'channelId': lastChannelId ?? 'ch-1',
      'modelId': lastModelId ?? 'gpt-x',
      'title': 'Chat',
      'running': running,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    },
    'cursor': 'c1',
    'turns': const [],
    'queue': running
        ? {
            'paused': false,
            'items': [
              {'id': 'q-1', 'text': '排队的问题', 'status': 'sending'},
            ],
          }
        : null,
  });

  @override
  Future<ConversationDetail> watchConversation(ConversationDetail previous) async =>
      previous;
}

Future<void> _pump(WidgetTester tester, DesktopSession session) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(home: ConversationPage(session: session, id: 'g1', general: true)),
  );
  await tester.pump();
}

void main() {
  setUp(() {
    DraftStore.instance.clearAll();
  });

  test('模型列表与切换的 RPC 参数', () async {
    final calls = <(String, Object?)>[];
    final session = DesktopSession(
      sampleProfile(),
      clientFactory: (endpoint) => _Capture(endpoint, calls),
    );
    final options = await session.listModels();
    expect(options.map((o) => o.channelId), ['ch-1', 'ch-2']);
    expect(calls.last.$1, 'models/list');
    await session.setConversationModel(
      'g1',
      'ch-2',
      'gpt-x',
      expectedChannelId: 'ch-1',
      expectedModelId: 'gpt-x',
    );
    expect(calls.last.$1, 'sessions/setModel');
    expect(asJsonMap(calls.last.$2), {
      'sessionId': 'g1',
      'channelId': 'ch-2',
      'modelId': 'gpt-x',
      'expectedChannelId': 'ch-1',
      'expectedModelId': 'gpt-x',
    });
    session.dispose();
  });

  testWidgets('同名模型按渠道区分，切换只改当前会话并带上期望值', (tester) async {
    final session = _ExperienceSession();
    await _pump(tester, session);
    // 输入框上方显示当前模型
    expect(find.text('模型：gpt-x'), findsOneWidget);
    await tester.tap(find.text('模型：gpt-x'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 渠道分组：同名模型通过渠道名区分，不可用模型禁用
    expect(find.text('渠道甲'), findsOneWidget);
    expect(find.text('渠道乙'), findsOneWidget);
    expect(find.text('停用渠道'), findsOneWidget);
    await tester.tap(find.text('渠道乙'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('gpt-x').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(session.calls, contains('model:g1/ch-2/gpt-x/ch-1/gpt-x'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('运行中禁止切换模型', (tester) async {
    final session = _ExperienceSession(running: true);
    await _pump(tester, session);
    await tester.tap(find.text('模型：gpt-x'));
    await tester.pump();
    expect(find.textContaining('回复进行中'), findsWidgets);
    expect(session.calls.where((c) => c.startsWith('model:')), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('运行中追加：显示排队快照并提交绑定轮次的入队请求', (tester) async {
    final session = _ExperienceSession(running: true);
    await _pump(tester, session);
    // 电脑端快照：排队项与发送状态
    expect(find.textContaining('排队中 · 1'), findsOneWidget);
    expect(find.textContaining('q-1'), findsNothing);
    expect(find.textContaining('正在发送'), findsWidgets);
    // 输入后点「排队发送」
    await tester.enterText(find.byType(TextField), '追加的问题');
    await tester.pump();
    await tester.tap(find.text('排队发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.calls, contains('enqueue:g1/r-live/追加的问题'));
    // 成功即清空输入与草稿
    expect(find.byType(TextField), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('旧轮次的追加被拒绝时保留草稿并说明', (tester) async {
    final session = _ExperienceSession(
      running: true,
      enqueueError: 'REMOTE_RUN_STALE',
    );
    await _pump(tester, session);
    await tester.enterText(find.byType(TextField), '应该保留');
    await tester.pump();
    await tester.tap(find.text('排队发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('草稿已保留'), findsOneWidget);
    expect(find.text('应该保留'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('旧电脑（无能力）不显示模型按钮与排队入口', (tester) async {
    final session = _LegacySession();
    await _pump(tester, session);
    expect(find.text('排队发送'), findsNothing);
    expect(find.textContaining('模型：'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  group('排队结果状态提示（区分 queued / sending / sent / removed）', () {
    Future<_ExperienceSession> pumpWith(
      WidgetTester tester,
      String status,
    ) async {
      DraftStore.instance.clearAll();
      final session = _ExperienceSession(running: true, enqueueStatus: status);
      await _pump(tester, session);
      await tester.enterText(find.byType(TextField), '待发送内容');
      await tester.pump();
      await tester.tap(find.text('排队发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      return session;
    }

    testWidgets('queued：提示已加入电脑端排队并清空提交版本草稿', (tester) async {
      final session = await pumpWith(tester, 'queued');
      expect(find.text('已加入电脑端排队，按顺序发送'), findsOneWidget);
      expect(find.text('待发送内容'), findsNothing);
      expect(
        DraftStore.instance.read(
          DraftKeys.conversation(session.profile.id, 'general', 'g1'),
        ),
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('sending：提示电脑端正在发送', (tester) async {
      await pumpWith(tester, 'sending');
      expect(find.text('电脑端正在发送这条排队消息'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('removed：不得提示排队成功或已发送，草稿保留且不自动重入队', (tester) async {
      final session = await pumpWith(tester, 'removed');
      // 明确告知已被电脑端移除，不误报排队成功 / 已发送
      expect(find.textContaining('已被电脑端移除'), findsOneWidget);
      expect(find.textContaining('已加入电脑端排队'), findsNothing);
      expect(find.textContaining('已发出'), findsNothing);
      // 草稿保留（输入框仍有原文），且没有再次请求入队
      expect(find.text('待发送内容'), findsOneWidget);
      expect(
        DraftStore.instance.read(
          DraftKeys.conversation(session.profile.id, 'general', 'g1'),
        ),
        '待发送内容',
      );
      expect(session.calls.where((c) => c.startsWith('enqueue:')).length, 1);
      // 手动再次发送时用新的请求标识（不会重复命中 removed 而被卡住）
      final before = session.calls.length;
      await tester.tap(find.text('排队发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(session.calls.length, before + 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('sent：重试命中的已发出消息按已发出提示，不提示排队成功', (tester) async {
      final session = await pumpWith(tester, 'sent');
      expect(find.text('这条消息已发出，不再排队'), findsOneWidget);
      expect(find.textContaining('已加入电脑端排队'), findsNothing);
      expect(find.text('待发送内容'), findsNothing);
      expect(
        DraftStore.instance.read(
          DraftKeys.conversation(session.profile.id, 'general', 'g1'),
        ),
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('提交成功只清提交版本', () {
    testWidgets('排队请求成功后输入已变化：保留新增输入与草稿', (tester) async {
      DraftStore.instance.clearAll();
      final session = _DelayedEnqueueSession();
      await _pump(tester, session);
      final key = DraftKeys.conversation(session.profile.id, 'general', 'g1');
      await tester.enterText(find.byType(TextField), '原始草稿');
      await tester.pump();
      await tester.tap(find.text('排队发送'));
      await tester.pump();
      // 请求未返回时继续输入
      await tester.enterText(find.byType(TextField), '原始草稿 追加');
      await tester.pump();
      expect(DraftStore.instance.read(key), '原始草稿 追加');
      session.gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // 新输入与对应草稿不被清掉
      expect(find.text('原始草稿 追加'), findsOneWidget);
      expect(DraftStore.instance.read(key), '原始草稿 追加');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('排队请求成功且输入未变化：清空输入与草稿', (tester) async {
      DraftStore.instance.clearAll();
      final session = _DelayedEnqueueSession();
      await _pump(tester, session);
      final key = DraftKeys.conversation(session.profile.id, 'general', 'g1');
      await tester.enterText(find.byType(TextField), '原样提交');
      await tester.pump();
      await tester.tap(find.text('排队发送'));
      await tester.pump();
      session.gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('原样提交'), findsNothing);
      expect(DraftStore.instance.read(key), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('普通发送成功后输入已变化：保留新增输入与草稿', (tester) async {
      DraftStore.instance.clearAll();
      final session = _DelayedSendSession();
      await _pump(tester, session);
      final key = DraftKeys.conversation(session.profile.id, 'general', 'g1');
      await tester.enterText(find.byType(TextField), '第一句');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      // 发送中输入框为只读，直接改控制器模拟“期间出现的新输入”。
      tester.widget<TextField>(find.byType(TextField)).controller!.text = '第一句 第二句';
      await tester.pump();
      session.gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('第一句 第二句'), findsOneWidget);
      expect(DraftStore.instance.read(key), '第一句 第二句');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

class _DelayedEnqueueSession extends _ExperienceSession {
  _DelayedEnqueueSession() : super(running: true);
  final gate = Completer<void>();

  @override
  Future<({String queueId, int position, String status})> enqueueConversation(
    String sessionId,
    String runId,
    String content, {
    required String requestId,
  }) async {
    calls.add('enqueue:$sessionId/$runId/$content');
    await gate.future;
    return (queueId: 'q-1', position: 1, status: 'queued');
  }
}

class _DelayedSendSession extends _ExperienceSession {
  _DelayedSendSession() : super(running: false);
  final gate = Completer<void>();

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
    calls.add('send:$content');
    await gate.future;
    return 'g1';
  }
}

class _LegacySession extends DesktopSession {
  _LegacySession() : super(sampleProfile());

  @override
  Future<ConversationDetail> conversation(String id) async => ConversationDetail({
    'session': {
      'id': 'g1',
      'projectId': 'p1',
      'scope': 'project',
      'title': '项目会话',
      'running': true,
      'updatedAt': 1,
    },
    'turns': const [],
  });

  @override
  Future<ConversationDetail> watchConversation(ConversationDetail previous) async =>
      previous;
}

class _Capture extends RemoteApiClient {
  _Capture(this.endpoint, this.calls)
    : super(endpointId: endpoint.endpointId, ticket: endpoint.ticket);

  final dynamic endpoint;
  final List<(String, Object?)> calls;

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
    if (method == 'hello') {
      return {
        'protocolVersion': 1,
        'methods': ['hello', 'models/list', 'sessions/setModel'],
        'limits': {'listLimitMax': 100, 'submitMaxTtlMs': 300000},
        'capabilities': ['run-status', 'model-select'],
      };
    }
    if (method == 'models/list') {
      return {
        'items': [
          {
            'channelId': 'ch-1',
            'channelLabel': '渠道甲',
            'provider': 'openai',
            'modelId': 'gpt-x',
            'label': 'gpt-x',
            'available': true,
          },
          {
            'channelId': 'ch-2',
            'channelLabel': '渠道乙',
            'provider': 'deepseek',
            'modelId': 'gpt-x',
            'label': 'gpt-x',
            'available': true,
          },
        ],
      };
    }
    if (method == 'sessions/setModel') {
      return {
        'id': 'g1',
        'projectId': '',
        'scope': 'general',
        'title': 'Chat',
        'channelId': 'ch-2',
        'modelId': 'gpt-x',
        'updatedAt': 1,
      };
    }
    return const {};
  }
}
