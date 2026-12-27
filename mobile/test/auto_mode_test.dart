import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/conversation_page.dart';
import 'package:nioma_remote/src/widgets/auto_mode_switch.dart';

import 'debug_test.dart' show sampleProfile;

class _CaptureClient extends RemoteApiClient {
  _CaptureClient(this.endpoint, this.calls, this.responses)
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
    return const {};
  }
}

const _hello = {
  'protocolVersion': 1,
  'methods': [
    'hello',
    'sessions/list',
    'sessions/get',
    'sessions/send',
    'sessions/setAutoMode',
  ],
  'capabilities': ['auto-mode'],
};

class _AutoSession extends DesktopSession {
  _AutoSession({this.autoMode = false, this.scope = 'project'})
    : super(sampleProfile());

  bool autoMode;
  final String scope;
  final calls = <String>[];

  @override
  bool get supportsAutoMode => true;

  @override
  Future<ConversationDetail> conversation(String id) async => ConversationDetail({
    'session': {
      'id': id,
      'projectId': scope == 'project' ? 'p1' : '',
      'scope': scope,
      if (scope == 'general') 'tools': 'auto',
      'autoMode': autoMode,
      'title': '修复登录',
      'running': false,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    },
    'turns': const [],
  });

  @override
  Future<ConversationDetail> watchConversation(
    ConversationDetail previous,
  ) async => previous;

  @override
  Future<Conversation> setConversationAutoMode(
    String sessionId,
    bool autoMode, {
    bool? expectedAutoMode,
  }) async {
    calls.add('auto:$sessionId/$autoMode/${expectedAutoMode ?? ''}');
    this.autoMode = autoMode;
    return Conversation({
      'id': sessionId,
      'projectId': scope == 'project' ? 'p1' : '',
      'scope': scope,
      'autoMode': autoMode,
      'title': '修复登录',
      'running': false,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    });
  }
}

void main() {
  group('auto-mode capability and DTO', () {
    test('hello 能力协商：显式 auto-mode + sessions/setAutoMode 才支持', () {
      final supported = RemoteHelloInfo.fromJson(_hello);
      expect(supported.supportsAutoMode, isTrue);
      final old = RemoteHelloInfo.fromJson({'protocolVersion': 1, 'methods': []});
      expect(old.supportsAutoMode, isFalse);
      // 有方法没标记、或有标记没方法都不算支持
      expect(
        RemoteHelloInfo.fromJson({
          'protocolVersion': 1,
          'methods': ['sessions/setAutoMode'],
          'capabilities': const <String>[],
        }).supportsAutoMode,
        isFalse,
      );
      expect(
        RemoteHelloInfo.fromJson({
          'protocolVersion': 1,
          'methods': const <String>[],
          'capabilities': ['auto-mode'],
        }).supportsAutoMode,
        isFalse,
      );
    });

    test('Conversation 解析 autoMode；旧电脑缺失时为 false', () {
      final on = Conversation({
        'id': 'p1',
        'projectId': 'proj',
        'scope': 'project',
        'autoMode': true,
        'title': '修复登录',
        'updatedAt': 1,
      });
      expect(on.autoMode, isTrue);
      final legacy = Conversation({
        'id': 'p2',
        'projectId': 'proj',
        'title': '旧会话',
        'updatedAt': 1,
      });
      expect(legacy.autoMode, isFalse);
    });

    test('DesktopSession.setConversationAutoMode 传目标值与期望值并解析结果', () async {
      final calls = <(String, Object?)>[];
      final session = DesktopSession(
        sampleProfile(),
        clientFactory: (endpoint) => _CaptureClient(
          endpoint,
          calls,
          {
            'hello': (_) => _hello,
            'sessions/setAutoMode': (params) => {
              'id': 'p1',
              'projectId': 'proj',
              'scope': 'project',
              'autoMode': asJsonMap(params)['autoMode'],
              'title': '修复登录',
              'updatedAt': 1,
            },
          },
        ),
      );
      final updated = await session.setConversationAutoMode(
        'p1',
        true,
        expectedAutoMode: false,
      );
      expect(updated.autoMode, isTrue);
      final call = calls.singleWhere((c) => c.$1 == 'sessions/setAutoMode');
      expect(asJsonMap(call.$2), {
        'sessionId': 'p1',
        'autoMode': true,
        'expectedAutoMode': false,
      });
      session.dispose();
    });
  });

  group('AutoModeSwitch widget', () {
    testWidgets('展示「全自动」文字、开关，禁用时显示原因', (tester) async {
      bool? toggled;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AutoModeSwitch(value: false, onChanged: (v) => toggled = v),
          ),
        ),
      );
      expect(find.text('全自动'), findsOneWidget);
      await tester.tap(find.byType(Switch));
      expect(toggled, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AutoModeSwitch(
              value: true,
              onChanged: null,
              lockedReason: '正在切换',
            ),
          ),
        ),
      );
      expect(find.text('全自动 · 免问'), findsOneWidget);
      expect(find.text('正在切换'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    });
  });

  group('ConversationPage 全自动开关', () {
    Future<void> pumpConversation(
      WidgetTester tester,
      DesktopSession session, {
      String id = 'p1',
      bool general = false,
    }) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: ConversationPage(session: session, id: id, general: general),
        ),
      );
      await tester.pump();
    }

    testWidgets('开启全自动前二次确认，成功后按宿主状态刷新；关闭不再确认', (tester) async {
      final session = _AutoSession();
      await pumpConversation(tester, session);

      expect(find.text('全自动'), findsOneWidget);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(find.text('开启全自动模式'), findsOneWidget);
      expect(find.textContaining('未授权的路径仍然写不进去'), findsOneWidget);

      // 取消：不发 RPC
      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(session.calls, isEmpty);

      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.tap(find.text('开启全自动'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.calls, contains('auto:p1/true/false'));
      expect(find.text('全自动 · 免问'), findsOneWidget);

      // 关闭直接走（无确认弹窗）
      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.calls, contains('auto:p1/false/true'));
      expect(find.text('全自动'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('通用会话不显示全自动开关', (tester) async {
      final session = _AutoSession(scope: 'general');
      await pumpConversation(tester, session, id: 'g1', general: true);
      expect(find.text('全自动'), findsNothing);
      expect(find.byType(AutoModeSwitch), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
