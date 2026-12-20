import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/home_page.dart';
import 'package:nioma_remote/src/store.dart';
import 'package:nioma_remote/src/widgets/approval_card.dart';

RemoteApprovalEntry makeEntry({
  String risk = 'normal',
  bool canApprove = true,
  bool canReject = true,
  bool requiresLongPress = false,
  bool otherDeviceTask = false,
  String note = '普通风险操作',
}) =>
    RemoteApprovalEntry(
      id: 'int-1',
      ruleId: risk == 'high' ? 'sudo' : risk == 'out_of_scope' ? 'sandbox-write-scope' : 'rm-recursive',
      ruleTitle: risk == 'high' ? '管理员权限命令' : risk == 'out_of_scope' ? '写入授权目录之外' : '递归删除',
      command: 'sudo rm -rf /tmp/x',
      cwd: '/tmp/p1',
      targetPath: risk == 'out_of_scope' ? '/etc/hosts' : null,
      risk: risk,
      canApprove: canApprove,
      canReject: canReject,
      requiresLongPress: requiresLongPress,
      note: note,
      taskId: 'wt-1',
      taskTitle: '待审批任务',
      projectId: 'p1',
      toolName: 'bash',
      preview: const ['将删除 /tmp/x'],
      expiresAt: DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch,
      otherDeviceTask: otherDeviceTask,
    );

Future<void> pumpCard(
  WidgetTester tester,
  RemoteApprovalEntry entry,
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
  testWidgets('normal risk approval asks for single confirmation', (tester) async {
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

  testWidgets('high risk approval requires holding 1.5s before the confirm dialog', (tester) async {
    final decisions = <String>[];
    await pumpCard(
      tester,
      makeEntry(risk: 'high', requiresLongPress: true, note: '高危'),
      decisions,
    );

    expect(find.text('长按 1.5 秒批准'), findsOneWidget);
    expect(find.text('批准'), findsNothing);

    final gesture = await tester.startGesture(tester.getCenter(find.text('长按 1.5 秒批准')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('确认批准该操作？'), findsNothing);
    // 提前松开不会触发确认
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('确认批准该操作？'), findsNothing);
    expect(decisions, isEmpty);

    final second = await tester.startGesture(tester.getCenter(find.text('长按 1.5 秒批准')));
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    expect(find.text('确认批准该操作？'), findsOneWidget);
    await second.up();
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('批准执行')),
    );
    await tester.pumpAndSettle();
    expect(decisions, ['approve'], reason: 'hold to approve should call onDecide(approve)');
  });

  testWidgets('high risk entry without approveHighRisk cannot approve', (tester) async {
    final decisions = <String>[];
    await pumpCard(
      tester,
      makeEntry(
        risk: 'high',
        canApprove: false,
        requiresLongPress: true,
        note: '高危',
      ),
      decisions,
    );

    expect(find.text('长按 1.5 秒批准'), findsNothing);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.textContaining('批准高危项'), findsOneWidget);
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
      makeEntry(risk: 'out_of_scope', requiresLongPress: true, note: '该路径不在授权范围'),
      decisions,
    );

    expect(find.text('越界写入'), findsOneWidget);
    expect(find.text('目标路径'), findsOneWidget);
    expect(find.text('/etc/hosts'), findsOneWidget);
    expect(find.text('长按 1.5 秒批准'), findsOneWidget);
  });

  testWidgets('home page shows the empty state without paired desktops', (tester) async {
    final repo = ProfileRepository(MemoryKeyValueStore());
    await tester.pumpWidget(MaterialApp(home: HomePage(repository: repo)));
    await tester.pumpAndSettle();

    expect(find.text('还没有配对的电脑'), findsOneWidget);
    expect(find.text('扫码配对电脑'), findsWidgets);
  });
}
