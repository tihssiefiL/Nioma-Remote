import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/turn_changes_page.dart';

import 'debug_test.dart' show sampleProfile;

class ChangesSession extends DesktopSession {
  ChangesSession(this.changes, this.segments) : super(sampleProfile());
  final TurnChanges changes;
  final Map<String, ChangeDiffSegment> segments;

  @override
  bool get supportsTurnChanges => true;

  @override
  Future<TurnChanges> turnChanges({
    required String sessionId,
    required String turnId,
    String? cursor,
  }) async => changes;

  @override
  Future<ChangeDiffSegment> changeDiff({
    required String sessionId,
    required String turnId,
    required String changeId,
    String? cursor,
  }) async => segments[changeId]!;
}

final _diff = [
  '--- a/src/a.ts',
  '+++ b/src/a.ts',
  '@@ -1,3 +1,4 @@',
  ' const a = 1',
  '-const b = 2',
  '+const b = 3',
  '+const c = 4',
].join('\n');

void main() {
  testWidgets('turn changes show verification and open a diff with continue modify', (
    tester,
  ) async {
    final session = ChangesSession(
      TurnChanges(
        sessionId: 's1',
        turnId: 't1',
        status: 'failed',
        diffRecorded: true,
        verificationStatus: 'failed',
        verification: [
          RemoteVerificationItem(command: 'bun test', status: 'passed'),
          RemoteVerificationItem(
            command: 'bun run build',
            status: 'failed',
            detail: 'boom',
          ),
        ],
        items: [
          RemoteTurnChangeItem(
            id: 'chg-0',
            path: 'src/a.ts',
            operation: 'modified',
            added: 2,
            removed: 1,
            hasDiff: true,
          ),
          RemoteTurnChangeItem(
            id: 'chg-1',
            path: 'assets/logo.png',
            operation: 'added',
            hasDiff: false,
          ),
        ],
      ),
      {
        'chg-0': ChangeDiffSegment(
          id: 'chg-0',
          path: 'src/a.ts',
          diff: _diff,
          done: true,
        ),
        'chg-1': ChangeDiffSegment(
          id: 'chg-1',
          path: 'assets/logo.png',
          diff: '',
          done: true,
        ),
      },
    );
    String? reference;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                reference = await Navigator.push<String>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TurnChangesPage(
                      session: session,
                      sessionId: 's1',
                      turnId: 't1',
                    ),
                  ),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 验收记录：命令与失败摘要；文件列表。
    expect(find.text('自动验收'), findsOneWidget);
    expect(find.text('bun test'), findsOneWidget);
    expect(find.text('bun run build'), findsOneWidget);
    expect(find.text('boom'), findsOneWidget);
    expect(find.text('src/a.ts'), findsOneWidget);
    expect(find.textContaining('本轮未保存差异'), findsOneWidget);

    await tester.tap(find.text('src/a.ts'));
    await tester.pumpAndSettle();
    expect(find.text('const b = 3'), findsOneWidget);
    expect(find.text('const a = 1'), findsOneWidget);

    // 选中一行后「继续修改」把路径、轮次与行号带回原会话。
    await tester.tap(find.text('const b = 3'));
    await tester.pump();
    await tester.tap(find.text('继续修改'));
    await tester.pumpAndSettle();
    expect(reference, '继续修改 src/a.ts（轮次 t1，第 2 行）');
  });

  testWidgets('binary files and missing diff records show explicit notices', (
    tester,
  ) async {
    final session = ChangesSession(
      const TurnChanges(
        sessionId: 's1',
        turnId: 't1',
        items: [
          RemoteTurnChangeItem(id: 'chg-0', path: 'assets/logo.png', hasDiff: true),
          RemoteTurnChangeItem(id: 'chg-1', path: 'src/old.ts', hasDiff: false),
        ],
        diffRecorded: true,
      ),
      const {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: TurnChangesPage(session: session, sessionId: 's1', turnId: 't1'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('未执行'), findsOneWidget);

    await tester.tap(find.text('assets/logo.png'));
    await tester.pumpAndSettle();
    expect(find.text('二进制文件不支持差异预览。'), findsOneWidget);
    // 返回后打开未保存差异的文件。
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('src/old.ts'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本轮未保存该文件的差异'), findsOneWidget);
  });
}
