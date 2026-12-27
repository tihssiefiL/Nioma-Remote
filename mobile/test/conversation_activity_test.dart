import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/pages/conversation_page.dart';

import 'debug_test.dart' show sampleProfile;

/// 运行中轮次会话：每次轮询都推进阶段和内容，用来验证折叠状态不被打断。
class _LiveTurnSession extends DesktopSession {
  _LiveTurnSession({this.stepCount = 2}) : super(sampleProfile());

  final int stepCount;
  int polls = 0;

  Map<String, dynamic> _turn(int tick) {
    final thinkingPhase = tick.isEven;
    return {
      'id': 'run-live',
      'input': '检查项目',
      'text': '',
      'status': 'running',
      'thinking': thinkingPhase ? '先看配置 $tick' : '准备调用工具 $tick',
      'phase': thinkingPhase ? 'thinking' : 'tool',
      'steps': [
        for (var i = 0; i < stepCount; i++)
          {
            'name': i == 0 ? 'bash' : 'read_$i',
            'status': i == 0 ? 'running' : 'ok',
            'durationMs': i == 0 ? null : 12 + i,
            if (i == 0) 'inputSummary': 'bun test --tick $tick',
            if (i == stepCount - 1) 'output': 'last-output-$tick',
          },
      ],
    };
  }

  ConversationDetail _detail(int tick) => ConversationDetail({
    'session': {
      'id': 's1',
      'projectId': 'p1',
      'title': '测试会话',
      'running': true,
      'updatedAt': tick,
    },
    'cursor': 'c$tick',
    'turns': [_turn(tick)],
  });

  @override
  Future<ConversationDetail> conversation(String id) async => _detail(polls);

  @override
  Future<ConversationDetail> watchConversation(
    ConversationDetail previous,
  ) async {
    polls += 1;
    return _detail(polls);
  }
}

void main() {
  test('ConversationStep 解析工具摘要与输出，兼容旧版缺省字段', () {
    final withDetails = ConversationStep({
      'name': 'bash',
      'status': 'ok',
      'durationMs': 18,
      'inputSummary': 'bun test',
      'output': '全部通过',
    });
    expect(withDetails.hasDetails, isTrue);
    expect(withDetails.inputSummary, 'bun test');
    expect(withDetails.output, '全部通过');

    final legacy = ConversationStep({'name': 'bash', 'status': 'running'});
    expect(legacy.hasDetails, isFalse);
    expect(legacy.inputSummary, isNull);
    expect(legacy.output, isNull);
  });

  testWidgets('超过 40 个工具步骤也完整显示数量', (tester) async {
    final session = _LiveTurnSession(stepCount: 57);
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's1'),
      ),
    );
    await tester.pump();
    expect(find.text('工具调用（57）'), findsOneWidget);
    expect(find.byType(ListTile), findsNWidgets(57));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('运行中手动折叠思考与工具列表后，轮询更新不重置', (tester) async {
    final session = _LiveTurnSession();
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's1'),
      ),
    );
    await tester.pump();
    expect(find.text('先看配置 0'), findsOneWidget);
    expect(find.text('bash'), findsOneWidget);

    await tester.tap(find.text('思考过程'));
    await tester.pump();
    await tester.tap(find.text('工具调用（2）'));
    await tester.pump();
    expect(find.text('先看配置 0'), findsNothing);
    expect(find.text('bash'), findsNothing);

    // 80ms 后触发下一次 watch；阶段从 thinking 切到 tool、内容也变了。
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(session.polls, greaterThan(0));
    expect(find.text('先看配置 0'), findsNothing);
    expect(find.textContaining('准备调用工具'), findsNothing);
    expect(find.text('bash'), findsNothing);

    // 手动展开思考后，再经历阶段切换仍保持展开并显示新内容。
    await tester.tap(find.text('思考过程'));
    await tester.pump();
    expect(find.textContaining('准备调用工具'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.text('思考过程'), findsOneWidget);
    expect(
      find.textContaining('先看配置'),
      findsOneWidget,
      reason: '展开状态应跨轮询保留，阶段变化不应把思考块重新折叠',
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('工具步骤展示输入摘要，点击可展开输出', (tester) async {
    final session = _LiveTurnSession();
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationPage(session: session, id: 's1'),
      ),
    );
    await tester.pump();
    expect(find.text('bun test --tick 0'), findsOneWidget);
    expect(find.text('last-output-0'), findsNothing);

    await tester.tap(find.text('read_1'));
    await tester.pump();
    expect(find.text('last-output-0'), findsOneWidget);

    // 轮询更新后，用户已展开的步骤详情不会自动收起。
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.text('last-output-1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
