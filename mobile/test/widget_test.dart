import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/home_page.dart';
import 'package:nioma_remote/src/store.dart';
import 'package:nioma_remote/src/widgets/approval_card.dart';
import 'package:nioma_remote/src/widgets/interaction_cards.dart';
import 'debug_test.dart' show sampleProfile;

RemoteInteractionEntry makeEntry({
  String risk = 'normal',
  bool canApprove = true,
  bool canReject = true,
  bool requiresLongPress = false,
  String note = '普通风险操作',
}) => RemoteInteractionEntry(
  id: 'int-1',
  kind: 'approval',
  sessionId: 's1',
  runId: 'run-1',
  projectId: 'p1',
  expiresAt: DateTime.now()
      .add(const Duration(minutes: 2))
      .millisecondsSinceEpoch,
  taskId: 'wt-1',
  taskTitle: '待审批任务',
  ruleId: risk == 'high'
      ? 'sudo'
      : risk == 'out_of_scope'
      ? 'sandbox-write-scope'
      : 'rm-recursive',
  ruleTitle: risk == 'high'
      ? '管理员权限命令'
      : risk == 'out_of_scope'
      ? '写入授权目录之外'
      : '递归删除',
  command: 'sudo rm -rf /tmp/x',
  cwd: '/tmp/p1',
  targetPath: risk == 'out_of_scope' ? '/etc/hosts' : null,
  risk: risk,
  canApprove: canApprove,
  canReject: canReject,
  requiresLongPress: requiresLongPress,
  note: note,
  toolName: 'bash',
  preview: const ['将删除 /tmp/x'],
);

Future<void> pumpCard(
  WidgetTester tester,
  RemoteInteractionEntry entry,
  List<String> decisions,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ApprovalCard(
            entry: entry,
            onDecide: (decision) async {
              decisions.add(decision);
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  interactionTests();

  testWidgets('normal risk approval asks for single confirmation', (
    tester,
  ) async {
    final decisions = <String>[];
    await pumpCard(tester, makeEntry(), decisions);

    expect(find.text('普通风险'), findsOneWidget);
    expect(find.text('批准'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);

    await tester.tap(find.text('拒绝'));
    await tester.pumpAndSettle();
    expect(find.text('确认拒绝该操作？'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('拒绝')),
    );
    await tester.pumpAndSettle();
    expect(decisions, ['deny']);
  });

  testWidgets(
    'high risk approval requires holding 1.5s before the confirm dialog',
    (tester) async {
      final decisions = <String>[];
      await pumpCard(
        tester,
        makeEntry(risk: 'high', requiresLongPress: true, note: '高危'),
        decisions,
      );

      expect(find.text('长按 1.5 秒批准'), findsOneWidget);
      expect(find.text('批准'), findsNothing);

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('长按 1.5 秒批准')),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('确认批准该操作？'), findsNothing);
      // 提前松开不会触发确认
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('确认批准该操作？'), findsNothing);
      expect(decisions, isEmpty);

      final second = await tester.startGesture(
        tester.getCenter(find.text('长按 1.5 秒批准')),
      );
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump();
      expect(find.text('确认批准该操作？'), findsOneWidget);
      await second.up();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('批准执行'),
        ),
      );
      await tester.pumpAndSettle();
      expect(decisions, [
        'approve',
      ], reason: 'hold to approve should call onDecide(approve)');
    },
  );

  testWidgets('entry that only allows reject offers no approve action', (
    tester,
  ) async {
    final decisions = <String>[];
    await pumpCard(
      tester,
      makeEntry(
        risk: 'high',
        canApprove: false,
        canReject: true,
        requiresLongPress: true,
        note: '高危',
      ),
      decisions,
    );

    expect(find.text('长按 1.5 秒批准'), findsNothing);
    expect(find.text('拒绝'), findsOneWidget);
  });

  testWidgets('entry with no actions explains it must be handled on desktop', (
    tester,
  ) async {
    final decisions = <String>[];
    await pumpCard(
      tester,
      makeEntry(canApprove: false, canReject: false, note: '仅电脑处理'),
      decisions,
    );

    expect(find.text('批准'), findsNothing);
    expect(find.text('拒绝'), findsNothing);
    expect(find.textContaining('只能在电脑上处理'), findsOneWidget);
  });

  testWidgets('denied entry has no approve or reject actions', (tester) async {
    final decisions = <String>[];
    await pumpCard(
      tester,
      makeEntry(
        risk: 'denied',
        canApprove: false,
        canReject: false,
        note: '桌面策略禁止该操作，无法批准',
      ),
      decisions,
    );

    expect(find.text('批准'), findsNothing);
    expect(find.text('拒绝'), findsNothing);
    expect(find.textContaining('没有批准或拒绝入口'), findsOneWidget);
  });

  testWidgets('out of scope write shows the full target path', (tester) async {
    final decisions = <String>[];
    await pumpCard(
      tester,
      makeEntry(
        risk: 'out_of_scope',
        requiresLongPress: true,
        note: '该路径不在授权范围',
      ),
      decisions,
    );

    expect(find.text('越界写入'), findsOneWidget);
    expect(find.text('目标路径'), findsOneWidget);
    expect(find.text('/etc/hosts'), findsOneWidget);
    expect(find.text('长按 1.5 秒批准'), findsOneWidget);
  });

  testWidgets('settings rename dialog edits computer and phone names', (
    tester,
  ) async {
    final profile = sampleProfile().copyWith(
      label: '书房 MacBook',
      deviceName: '杨杨的 Pixel 9',
    );
    final repo = ProfileRepository(MemoryKeyValueStore());
    await repo.save(profile);
    await tester.pumpWidget(MaterialApp(home: SettingsPage(repository: repo)));
    await tester.pumpAndSettle();

    expect(find.text('书房 MacBook'), findsOneWidget);
    expect(find.text('移除本机档案'), findsNothing);
    await tester.tap(find.byTooltip('管理电脑'));
    await tester.pumpAndSettle();
    expect(find.textContaining('设备：杨杨的 Pixel 9'), findsOneWidget);
    await tester.tap(find.text('修改名称'));
    await tester.pumpAndSettle();

    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields, hasLength(2));
    expect(fields[0].controller?.text, '书房 MacBook');
    expect(fields[1].controller?.text, '杨杨的 Pixel 9');
    expect(find.text('电脑名称（显示在手机）'), findsOneWidget);
    expect(find.text('手机名称（显示在电脑设备列表）'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('home page shows the empty state without paired desktops', (
    tester,
  ) async {
    final repo = ProfileRepository(MemoryKeyValueStore());
    await tester.pumpWidget(MaterialApp(home: HomePage(repository: repo)));
    await tester.pumpAndSettle();

    expect(find.text('想聊点什么？'), findsOneWidget);
    expect(find.text('扫码配对电脑'), findsNothing);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('还没有配对的电脑'), findsOneWidget);
    expect(find.text('扫码配对电脑'), findsWidgets);
  });
}

RemoteInteractionEntry askEntry() => RemoteInteractionEntry(
  id: 'int-q',
  kind: 'ask_user',
  sessionId: 's1',
  runId: 'run-1',
  projectId: 'p1',
  expiresAt: DateTime.now()
      .add(const Duration(minutes: 2))
      .millisecondsSinceEpoch,
  taskTitle: '待回答问题',
  questions: const [
    AskUserQuestion(
      id: 'q1',
      header: '框架',
      question: '用哪个框架？',
      options: [
        AskUserOption(label: 'Vue'),
        AskUserOption(label: 'React'),
      ],
      multiple: false,
      allowCustom: false,
    ),
    AskUserQuestion(
      id: 'q2',
      header: '补充',
      question: '还有什么要求？',
      options: [],
      multiple: false,
      allowCustom: true,
    ),
  ],
);

RemoteInteractionEntry planEntry() => RemoteInteractionEntry(
  id: 'int-p',
  kind: 'plan',
  sessionId: 's1',
  runId: 'run-1',
  projectId: 'p1',
  expiresAt: DateTime.now()
      .add(const Duration(minutes: 10))
      .millisecondsSinceEpoch,
  goal: '给设置页加开关',
  steps: const ['读现有设置结构', '加开关并持久化'],
  scope: const ['src/settings.tsx'],
  verification: const ['bun run test'],
  risks: const ['改错保存逻辑'],
);

void interactionTests() {
  testWidgets('ask_user card collects chosen options and custom answers', (
    tester,
  ) async {
    String? decision;
    List<List<String>>? gotAnswers;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: InteractionCard(
              entry: askEntry(),
              onRespond: (value, {answers, feedback}) async {
                decision = value;
                gotAnswers = answers;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('用哪个框架？'), findsOneWidget);
    expect(find.text('单选'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(2));
    expect(find.byType(TextField), findsOneWidget);

    await tester.tap(find.text('React'));
    await tester.enterText(find.byType(TextField).last, '要暗色主题');
    await tester.pump();
    await tester.tap(find.text('提交回答'));
    await tester.pumpAndSettle();

    expect(decision, '');
    expect(gotAnswers, [
      ['React'],
      ['要暗色主题'],
    ]);
  });

  testWidgets('默认支持输入，多选能同时提交选项和补充内容', (tester) async {
    final entry = RemoteInteractionEntry.fromJson({
      'id': 'ask',
      'kind': 'ask_user',
      'sessionId': 's1',
      'runId': 'r',
      'projectId': 'p',
      'expiresAt': DateTime.now()
          .add(const Duration(minutes: 2))
          .millisecondsSinceEpoch,
      'questions': [
        {'id': 'a', 'question': '说明需求'},
        {
          'id': 'b',
          'question': '选择平台',
          'multiple': true,
          'options': [
            {'label': 'Android'},
            {'label': 'iOS'},
          ],
        },
      ],
    });
    List<List<String>>? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: InteractionCard(
              entry: entry,
              onRespond: (_, {answers, feedback}) async {
                result = answers;
              },
            ),
          ),
        ),
      ),
    );
    expect(find.text('多选'), findsOneWidget);
    expect(find.byIcon(Icons.check_box_outline_blank), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).first, ' 第一行\n第二行 ');
    await tester.tap(find.text('Android'));
    await tester.tap(find.text('iOS'));
    await tester.pump();
    expect(find.byIcon(Icons.check_box), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).last, '桌面');
    await tester.ensureVisible(find.text('提交回答'));
    await tester.tap(find.text('提交回答'));
    await tester.pumpAndSettle();
    expect(result, [
      ['第一行\n第二行'],
      ['Android', 'iOS', '桌面'],
    ]);
  });

  testWidgets('ask_user card skips every question only after confirmation', (
    tester,
  ) async {
    List<List<String>>? gotAnswers;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: InteractionCard(
              entry: askEntry(),
              onRespond: (value, {answers, feedback}) async {
                gotAnswers = answers;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('全部跳过'));
    await tester.pumpAndSettle();
    expect(find.text('跳过这些提问？'), findsOneWidget);
    await tester.tap(find.text('全部跳过').last);
    await tester.pumpAndSettle();
    expect(gotAnswers, [[], []]);
  });

  testWidgets('plan card approves or rejects with feedback', (tester) async {
    final calls = <(String, String?)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: InteractionCard(
              entry: planEntry(),
              onRespond: (decision, {answers, feedback}) async {
                calls.add((decision, feedback));
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('先确认执行方案'), findsOneWidget);
    expect(find.text('读现有设置结构'), findsOneWidget);
    expect(find.text('bun run test'), findsOneWidget);

    await tester.tap(find.text('批准执行'));
    await tester.pumpAndSettle();
    expect(calls.last, ('approve', null));

    await tester.enterText(find.byType(TextField), '别动配置文件');
    await tester.tap(find.text('调整后重来'));
    await tester.pumpAndSettle();
    expect(calls.last, ('reject', '别动配置文件'));
  });
}
