import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/attachments.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/drafts.dart';
import 'package:nioma_remote/src/error_hint.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/notifications.dart';
import 'package:nioma_remote/src/pages/turn_changes_page.dart';
import 'package:nioma_remote/src/store.dart';
import 'package:nioma_remote/src/widgets/attachment_chips.dart';
import 'package:nioma_remote/src/widgets/chat_composer.dart';

import 'debug_test.dart' show sampleProfile;

WorkerTask task({
  required String id,
  required String status,
  int attempt = 1,
}) => WorkerTask.fromJson({
  'id': id,
  'projectId': 'p1',
  'status': status,
  'attempt': attempt,
  'input': {'title': '标题', 'description': '描述', 'mode': 'readonly'},
});

RemoteInteractionEntry interaction({
  required String id,
  required String kind,
  String sessionId = 's1',
  String? taskId,
}) => RemoteInteractionEntry.fromJson({
  'id': id,
  'kind': kind,
  'sessionId': sessionId,
  'runId': 'r1',
  'projectId': 'p1',
  'expiresAt': DateTime.now().millisecondsSinceEpoch + 60000,
  if (taskId != null) 'taskId': taskId,
});

ConversationList chats(List<Map<String, dynamic>> items) => ConversationList(
  items: [
    for (final item in items) Conversation({'projectId': 'p1', 'title': '对话', ...item}),
  ],
);

void main() {
  group('notification events', () {
    test('classifies approval, ask_user, plan and run/task terminal states', () {
      final events = notificationEvents(
        [
          task(id: 't1', status: 'completed'),
          task(id: 't2', status: 'failed', attempt: 2),
          task(id: 't3', status: 'cancelled'),
          task(id: 't4', status: 'running'),
        ],
        [
          interaction(id: 'a1', kind: 'approval'),
          interaction(id: 'a2', kind: 'ask_user', taskId: 't1'),
          interaction(id: 'a3', kind: 'plan'),
        ],
        chats([
          {'id': 's1', 'lastRunId': 'r1', 'lastRunStatus': 'done'},
          {'id': 's2', 'lastRunId': 'r2', 'lastRunStatus': 'failed'},
          {'id': 's3', 'lastRunId': 'r3', 'lastRunStatus': 'stopped'},
          {'id': 's4', 'lastRunId': 'r4'},
          // Worker 会话不再重复提醒同一任务。
          {'id': 's5', 'workerTaskId': 't1', 'lastRunId': 'r5', 'lastRunStatus': 'done'},
        ]),
      );
      String category(String key) =>
          events.firstWhere((event) => event.key == key).category;
      expect(category('i:approval:session:s1:a1'), 'approval');
      expect(category('i:ask_user:task:t1:a2'), 'ask_user');
      expect(category('i:plan:session:s1:a3'), 'plan');
      expect(category('s:s1:r1:done'), 'success');
      expect(category('s:s2:r2:failed'), 'failed');
      expect(category('s:s3:r3:stopped'), 'stopped');
      expect(category('s:s4:r4:reply'), 'reply');
      expect(events.any((event) => event.key.startsWith('s:s5:')), isFalse);
      expect(category('t:t1:1:completed'), 'success');
      expect(category('t:t2:2:failed'), 'failed');
      expect(category('t:t3:1:cancelled'), 'stopped');
      expect(events.any((event) => event.key.startsWith('t:t4:')), isFalse);
      // 任务交互定位到任务，对话交互定位到待处理卡片。
      expect(
        events.firstWhere((event) => event.key == 'i:ask_user:task:t1:a2').targetKind,
        'task',
      );
      expect(
        events.firstWhere((event) => event.key == 'i:approval:session:s1:a1').targetKind,
        'pending',
      );
    });

    test('does not duplicate an interaction present in both lists', () {
      final events = notificationEvents(
        [],
        [interaction(id: 'a1', kind: 'approval')],
        chats([
          {'id': 's1', 'pendingInteractionId': 'a1'},
        ]),
      );
      expect(events.where((event) => event.key.contains('a1')), hasLength(1));
      expect(events.single.key, 'i:approval:session:s1:a1');
    });

    test('falls back to a pending event when the summary has an unknown interaction', () {
      final events = notificationEvents(
        [],
        [],
        chats([
          {'id': 's1', 'pendingInteractionId': 'a1'},
        ]),
      );
      expect(events.single.key, 'p:s1:a1');
      expect(events.single.targetKind, 'pending');
      expect(events.single.isPending, isTrue);
    });

    test('parses both legacy and new notification payloads', () {
      final legacy = NotificationTarget.parse(jsonEncode(['rd-1', 'session', 's1']));
      expect(legacy?.kind, 'session');
      expect(legacy?.targetId, 's1');
      expect(legacy?.sessionId, isNull);
      final next = NotificationTarget.parse(
        jsonEncode(['rd-1', 'pending', 'a1', 's1']),
      );
      expect(next?.kind, 'pending');
      expect(next?.sessionId, 's1');
      expect(NotificationTarget.parse('not-json'), isNull);
      expect(NotificationTarget.parse(jsonEncode(['rd-1', 'other', 'x'])), isNull);
    });
  });

  group('notification delivery', () {
    Future<List<String>> setUpPlugin() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterLocalNotificationsPlatform.instance =
          AndroidFlutterLocalNotificationsPlugin();
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dexterous.com/flutter/local_notifications');
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      return calls;
    }

    test('first enable only notifies pending items, never replays history', () async {
      final calls = await setUpPlugin();
      final store = MemoryKeyValueStore();
      await store.write('notification_enabled', '1');
      await notifyUpdates(
        store,
        'device',
        [task(id: 't1', status: 'completed')],
        [interaction(id: 'a1', kind: 'approval')],
        chats([
          {'id': 's1', 'lastRunId': 'r1', 'lastRunStatus': 'done'},
        ]),
      );
      // 只弹待处理的审批；历史完成的任务与会话不重放。
      expect(calls.where((method) => method == 'show'), hasLength(1));

      // 刷新 / 分页变化 / 重连（同一批事件再次出现）不再弹出。
      calls.clear();
      await notifyUpdates(
        store,
        'device',
        [task(id: 't1', status: 'completed')],
        [interaction(id: 'a1', kind: 'approval')],
        chats([
          {'id': 's1', 'lastRunId': 'r1', 'lastRunStatus': 'done'},
        ]),
      );
      expect(calls, isEmpty);

      // 列表暂时为空后又出现同一事件：已见集合保留，不重放。
      await notifyUpdates(store, 'device', [], [], const ConversationList());
      await notifyUpdates(
        store,
        'device',
        [task(id: 't1', status: 'completed')],
        [interaction(id: 'a1', kind: 'approval')],
        chats([
          {'id': 's1', 'lastRunId': 'r1', 'lastRunStatus': 'done'},
        ]),
      );
      expect(calls, isEmpty);

      // 新事件（会话失败）才提醒。
      await notifyUpdates(
        store,
        'device',
        [],
        [],
        chats([
          {'id': 's2', 'lastRunId': 'r2', 'lastRunStatus': 'failed'},
        ]),
      );
      expect(calls.where((method) => method == 'show'), hasLength(1));
    });

    test('foreground updates record seen events without posting notifications', () async {
      final calls = await setUpPlugin();
      final store = MemoryKeyValueStore();
      await store.write('notification_enabled', '1');
      await notifyUpdates(
        store,
        'device',
        [],
        [],
        chats([
          {'id': 's1', 'lastRunId': 'r1', 'lastRunStatus': 'done'},
        ]),
        foreground: true,
      );
      expect(calls, isEmpty);
      expect(await store.read('notify_seen_device'), contains('s:s1:r1:done'));
    });
  });

  group('remote error hints', () {
    test('explains REMOTE_DEVICE_UNKNOWN with binding and multi-instance causes', () {
      final hinted = withRemoteErrorHint(
        'REMOTE_DEVICE_UNKNOWN: 设备未配对或已撤销',
      );
      expect(hinted, contains('另一个 Nioma 实例'));
      expect(hinted, contains('解除绑定'));
      expect(withRemoteErrorHint('TIMEOUT: 连接超时'), 'TIMEOUT: 连接超时');
    });
  });

  group('diff parsing', () {
    test('extracts line numbers and signs from a unified diff', () {
      final diff = [
        '--- a/src/a.ts',
        '+++ b/src/a.ts',
        '@@ -10,4 +10,5 @@',
        ' const a = 1',
        '-const b = 2',
        '+const b = 3',
        '+const c = 4',
        ' const d = 5',
      ].join('\n');
      final lines = parseUnifiedDiff(diff);
      expect(lines.first.sign, '@');
      expect(lines[1].oldLine, 10);
      expect(lines[1].newLine, 10);
      expect(lines[1].sign, ' ');
      expect(lines[2].sign, '-');
      expect(lines[2].oldLine, 11);
      expect(lines[2].newLine, isNull);
      expect(lines[3].sign, '+');
      expect(lines[3].newLine, 11);
      expect(lines[4].newLine, 12);
      expect(lines[5].newLine, 13);
      expect(lines[5].oldLine, 12);
    });
  });

  group('conversation models', () {
    test('parses lastRunStatus, turn attachments and change summaries', () {
      final conversation = Conversation({
        'id': 's1',
        'projectId': 'p1',
        'title': '对话',
        'running': false,
        'lastRunId': 'r1',
        'lastRunStatus': 'failed',
      });
      expect(conversation.lastRunStatus, 'failed');
      final turn = ConversationTurn({
        'id': 'r1',
        'input': '改一下',
        'text': '完成',
        'status': 'done',
        'startedAt': 1766551200000,
        'attachments': [
          {
            'id': 'att-1',
            'name': '截图.png',
            'mimeType': 'image/png',
            'size': 2048,
            'kind': 'image',
          },
        ],
        'changes': [
          {'path': 'src/a.ts', 'added': 3, 'removed': 1, 'hasDiff': true},
          {'path': 'src/b.ts', 'added': 2, 'removed': 0, 'isNew': true},
        ],
      });
      expect(turn.attachments.single.name, '截图.png');
      expect(turn.attachments.single.isImage, isTrue);
      expect(turn.changes, hasLength(2));
      expect(turn.addedLines, 5);
      expect(turn.removedLines, 1);
      expect(turn.changes[1].isNew, isTrue);
      expect(turn.startedAt, 1766551200000);
    });

    test('keeps the message time when a live update replaces the last turn', () {
      final session = {
        'id': 's1',
        'projectId': 'p1',
        'title': '对话',
        'running': true,
      };
      final previous = ConversationDetail({
        'session': session,
        'cursor': 'c1',
        'turns': [
          {
            'id': 'r1',
            'input': '改一下',
            'text': '',
            'status': 'running',
            'startedAt': 1766551200000,
          },
        ],
      });
      final updated = ConversationDetail({
        'session': session,
        'cursor': 'c2',
        'turns': const [],
        'update': {
          'id': 'r1',
          'text': '完成了',
          'status': 'running',
        },
      }, previous: previous);
      expect(updated.turns.single.input, '改一下');
      expect(updated.turns.single.text, '完成了');
      expect(updated.turns.single.startedAt, 1766551200000);
    });

    test('parses changes list and diff segment responses', () {
      final changes = TurnChanges.fromJson({
        'sessionId': 's1',
        'turnId': 'r1',
        'status': 'failed',
        'diffRecorded': true,
        'verificationStatus': 'failed',
        'verification': [
          {'command': 'bun test', 'status': 'passed'},
          {'command': 'bun run build', 'status': 'failed', 'detail': 'boom'},
        ],
        'items': [
          {'id': 'chg-0', 'path': 'src/a.ts', 'operation': 'modified', 'added': 3, 'removed': 1, 'hasDiff': true},
        ],
        'nextCursor': '50',
      });
      expect(changes.items.single.path, 'src/a.ts');
      expect(changes.nextCursor, '50');
      expect(changes.verificationStatus, 'failed');
      expect(changes.verification.last.detail, 'boom');
      final segment = ChangeDiffSegment.fromJson({
        'id': 'chg-0',
        'path': 'src/a.ts',
        'diff': '+a',
        'done': false,
        'nextCursor': '400',
        'truncated': 'desktop-cap',
      });
      expect(segment.done, isFalse);
      expect(segment.nextCursor, '400');
      expect(segment.truncated, 'desktop-cap');
    });
  });

  group('attachment upload', () {
    test('uploads chunks in order with digest and returns remote id', () async {
      final session = FakeUploadSession();
      final updates = <ComposerAttachment>[];
      final uploader = AttachmentUploader(session, onUpdate: updates.add);
      final bytes = utf8.encode('abcdefghij');
      final item = ComposerAttachment(
        localId: 'l1',
        name: 'note.txt',
        mimeType: 'text/plain',
        size: bytes.length,
        bytes: Uint8List.fromList(bytes),
      );
      final result = await uploader.upload(
        item,
        projectId: 'p1',
        sessionId: 's1',
      );
      expect(result.isUploaded, isTrue);
      expect(result.remoteId, 'att-1');
      expect(session.chunkIndexes, [0, 1, 2]);
      expect(session.finishedSha, sha256.convert(bytes).toString());
      expect(session.beginArgs?.sessionId, 's1');
      expect(session.beginArgs?.draftId, isNull);
      expect(updates.last.progress, 1);
    });

    test('draft uploads pass draftId and fail clearly when unsupported', () async {
      final session = FakeUploadSession();
      final uploader = AttachmentUploader(session);
      final bytes = utf8.encode('abc');
      final item = ComposerAttachment(
        localId: 'l1',
        name: 'a.txt',
        mimeType: 'text/plain',
        size: bytes.length,
        bytes: Uint8List.fromList(bytes),
      );
      await uploader.upload(item, projectId: 'p1', draftId: 'draft-1');
      expect(session.beginArgs?.draftId, 'draft-1');
      expect(session.beginArgs?.sessionId, isNull);

      final legacy = FakeUploadSession(supported: false);
      final failed = await AttachmentUploader(legacy).upload(
        item,
        projectId: 'p1',
        draftId: 'draft-1',
      );
      expect(failed.isFailed, isTrue);
      expect(failed.error, contains('升级电脑端'));
    });

    test('cancel aborts the upload and marks it failed', () async {
      final session = FakeUploadSession(chunkDelay: const Duration(milliseconds: 5));
      final uploader = AttachmentUploader(session);
      final bytes = utf8.encode('abcdefghij');
      final item = ComposerAttachment(
        localId: 'l1',
        name: 'note.txt',
        mimeType: 'text/plain',
        size: bytes.length,
        bytes: Uint8List.fromList(bytes),
      );
      final future = uploader.upload(item, projectId: 'p1', sessionId: 's1');
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await uploader.cancel(item);
      final result = await future;
      expect(result.isFailed, isTrue);
      expect(session.aborted, isTrue);
    });
  });

  group('draft store', () {
    test('keeps drafts per key and clears on demand', () {
      final store = DraftStore.instance;
      store.clearAll();
      store.write('new:rd-1', '新会话草稿');
      store.write('conv:rd-1:s1', '会话草稿');
      expect(store.read('new:rd-1'), '新会话草稿');
      expect(store.read('conv:rd-1:s1'), '会话草稿');
      expect(store.read('conv:rd-2:s1'), isNull);
      store.write('new:rd-1', '');
      expect(store.read('new:rd-1'), isNull);
      store.clearAll();
    });
  });

  group('composer attachment UI', () {
    testWidgets('shows attachment states and blocks send when one failed', (
      tester,
    ) async {
      final controller = TextEditingController(text: '带附件');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatComposer(
              controller: controller,
              busy: false,
              onSend: null,
              attachmentsEnabled: true,
              attachments: [
                const ComposerAttachment(
                  localId: 'l1',
                  name: 'note.txt',
                  mimeType: 'text/plain',
                  size: 10,
                  state: AttachmentState.failed,
                  error: '上传失败',
                ),
              ],
              blockedReason: '有附件上传失败，移除或重试后再发送',
            ),
          ),
        ),
      );
      expect(find.text('note.txt'), findsOneWidget);
      expect(find.text('上传失败'), findsOneWidget);
      expect(find.text('有附件上传失败，移除或重试后再发送'), findsOneWidget);
      expect(find.byTooltip('添加图片或文件'), findsOneWidget);
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      controller.dispose();
    });

    testWidgets('hides the attachment entry when the desktop is old', (
      tester,
    ) async {
      final controller = TextEditingController(text: '文本');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatComposer(
              controller: controller,
              busy: false,
              onSend: () {},
              attachmentsEnabled: false,
            ),
          ),
        ),
      );
      expect(find.byTooltip('添加图片或文件'), findsNothing);
      controller.dispose();
    });

    testWidgets('history attachments show name, type and size', (tester) async {
      int? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HistoryAttachments(
              onOpen: (index) => opened = index,
              items: const [
                RemoteAttachmentInfo(
                  id: 'a1',
                  name: '截图.png',
                  mimeType: 'image/png',
                  size: 2048,
                  kind: 'image',
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('截图.png'), findsOneWidget);
      await tester.tap(find.text('截图.png'));
      expect(opened, 0);
      expect(find.textContaining('PNG'), findsOneWidget);
      expect(find.textContaining('KB'), findsOneWidget);
    });
  });
}

class FakeUploadSession extends DesktopSession {
  FakeUploadSession({this.supported = true, this.chunkDelay = Duration.zero})
    : super(sampleProfile());
  final bool supported;
  final Duration chunkDelay;
  final List<int> chunkIndexes = [];
  String? finishedSha;
  bool aborted = false;
  ({String? sessionId, String? draftId})? beginArgs;

  @override
  bool get supportsAttachments => supported;

  @override
  RemoteAttachmentLimits? get attachmentLimits => const RemoteAttachmentLimits(
    chunkSize: 4,
    maxPerTurn: 8,
  );

  @override
  Future<AttachmentBeginResult> beginAttachment({
    required String projectId,
    required String name,
    required int size,
    String? mimeType,
    String? sessionId,
    String? draftId,
  }) async {
    beginArgs = (sessionId: sessionId, draftId: draftId);
    return const AttachmentBeginResult(
      uploadId: 'u1',
      chunkSize: 4,
      expiresAt: 0,
    );
  }

  @override
  Future<int> uploadAttachmentChunk({
    required String uploadId,
    required int index,
    required String dataBase64,
  }) async {
    if (chunkDelay > Duration.zero) await Future<void>.delayed(chunkDelay);
    chunkIndexes.add(index);
    return index + 1;
  }

  @override
  Future<RemoteAttachmentInfo> finishAttachment({
    required String uploadId,
    String? sha256,
  }) async {
    finishedSha = sha256;
    return const RemoteAttachmentInfo(
      id: 'att-1',
      name: 'note.txt',
      mimeType: 'text/plain',
      size: 10,
    );
  }

  @override
  Future<bool> abortAttachment(String uploadId) async {
    aborted = true;
    return true;
  }
}
