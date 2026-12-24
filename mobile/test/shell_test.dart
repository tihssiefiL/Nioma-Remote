import 'package:flutter/services.dart';
import 'package:nioma_remote/src/iroh_net.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/desktop_page.dart';
import 'package:nioma_remote/src/pages/tasks_page.dart';
import 'package:nioma_remote/src/store.dart';
import 'debug_test.dart' show sampleProfile;

class ShellFakeSession extends DesktopSession {
  ShellFakeSession(super.profile);
  @override
  Future<RemoteProfileNames?> getProfileNames() async => null;
  @override
  Future<List<RemoteProjectSummary>> listProjects() async => const [
    RemoteProjectSummary(id: 'p1', name: '项目一'),
  ];
  @override
  Future<List<WorkerTask>> listTasks({String? projectId, int? limit}) async => [
    WorkerTask.fromJson({
      'id': 't1',
      'projectId': 'p1',
      'status': 'running',
      'input': {'title': '检查页面样式', 'description': '', 'mode': 'write'},
      'attempt': 1,
      'createdAt': DateTime.now().millisecondsSinceEpoch - 120000,
    }),
    WorkerTask.fromJson({
      'id': 't2',
      'projectId': 'p1',
      'status': 'completed',
      'input': {'title': '补测试', 'description': '', 'mode': 'readonly'},
      'attempt': 1,
      'createdAt': DateTime.now().millisecondsSinceEpoch - 3600000,
    }),
  ];
  @override
  Future<List<RemoteInteractionEntry>> listInteractions({
    String? projectId,
    String? taskId,
    String? sessionId,
  }) async => [
    RemoteInteractionEntry(
      id: 'ia-1',
      kind: 'approval',
      sessionId: 's1',
      runId: 'r1',
      projectId: 'p1',
      expiresAt: DateTime.now().millisecondsSinceEpoch + 600000,
      ruleId: 'run-test',
      ruleTitle: '运行移动端测试',
      command: 'flutter test',
      cwd: '/tmp',
      risk: 'normal',
      canApprove: true,
      canReject: true,
      note: '在项目目录内运行测试',
    ),
  ];
  @override
  Future<ConversationList> conversations() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return ConversationList(
      items: [
        Conversation({
          'id': 's1',
          'projectId': 'p1',
          'title': '检查项目配置',
          'running': true,
          'updatedAt': now,
        }),
        Conversation({
          'id': 's2',
          'projectId': 'p1',
          'title': '合并改动',
          'lastRunStatus': 'completed',
          'updatedAt': now,
        }),
      ],
    );
  }
}

void main() {
  testWidgets('new mobile shell renders workbench, sessions, settings, tasks', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final profile = sampleProfile();
    const channel = MethodChannel('com.nioma.remote/iroh');
    final messenger = tester.binding.defaultBinaryMessenger;
    var disconnected = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'disconnect') disconnected = true;
      if (call.method == 'path') {
        return {
          'mode': 'relay',
          'addr': 'https://relay.example',
          'rttMs': 42,
          'elapsedSeconds': 75,
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await IrohNet.connect(profile.selectedEndpoint!.endpointId, 'ticket');
    expect(IrohNet.compactPath({'mode': 'direct', 'rttMs': 8}), '直连 · 8ms');

    final repo = ProfileRepository(MemoryKeyValueStore());
    await repo.save(profile);
    final session = ShellFakeSession(profile);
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
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Nioma'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('调试电脑'), findsOneWidget);
    expect(find.byTooltip('任务列表'), findsOneWidget);
    expect(find.text('待你处理 · 1'), findsOneWidget);
    expect(find.text('正在运行 · 1'), findsOneWidget);
    expect(find.text('检查项目配置'), findsOneWidget);
    expect(find.text('合并改动'), findsOneWidget);

    await tester.tap(find.text('会话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('全部项目'), findsOneWidget);
    expect(find.text('新对话'), findsOneWidget);
    expect(find.text('检查项目配置'), findsOneWidget);

    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('消息通知'), findsOneWidget);
    expect(find.text('扫码配对电脑'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);

    await tester.tap(find.text('工作台').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('调试电脑'));
    await tester.pumpAndSettle();
    expect(find.text('选择电脑'), findsOneWidget);
    expect(find.text('中继 · 42ms'), findsWidgets);
    expect(find.textContaining('https://relay.example'), findsOneWidget);
    // 线路快照的 75 秒不代表应用层已在线的时长。
    expect(find.textContaining('已连接  00:00:'), findsOneWidget);
    expect(find.textContaining('0:01:15'), findsNothing);
    await tester.tap(find.text('重新连接'));
    await tester.pumpAndSettle();
    expect(disconnected, isTrue);
    expect(find.textContaining('https://relay.example'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byTooltip('任务列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TasksPage), findsOneWidget);
    expect(find.text('进行中 · 1'), findsOneWidget);
    expect(find.text('已结束 · 1'), findsOneWidget);
    expect(find.text('检查页面样式'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
