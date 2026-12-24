import 'dart:io';
import 'package:nioma_remote/src/attachment_cache.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/attachment_page.dart';
import 'debug_test.dart' show sampleProfile;
import 'routes_test.dart' show RouteClient;

const file = RemoteAttachmentInfo(
  id: 'f',
  name: 'test.txt',
  size: 6,
  mimeType: 'text/plain',
);
void main() {
  test('增量消息保留用户上传的图片', () {
    final session = {'id': 's', 'projectId': 'p', 'title': 'test'};
    final first = ConversationDetail({
      'session': session,
      'turns': [
        {
          'id': 'r',
          'input': '说明',
          'text': '',
          'status': 'running',
          'attachments': [
            {'id': 'image', 'kind': 'image', 'name': 'a.png', 'size': 1},
          ],
        },
      ],
    });
    final next = ConversationDetail({
      'session': session,
      'update': {'id': 'r', 'text': '回答', 'status': 'running'},
    }, previous: first);
    expect(next.turns.single.attachments.single.id, 'image');
  });
  testWidgets('新会话附件换 ID 后仍能用本地字节预览', (tester) async {
    final session = DesktopSession(
      sampleProfile(),
      cache: AttachmentCache(
        sampleProfile(),
        root: () async => throw const FileSystemException('缓存不可用'),
      ),
      clientFactory: (e) => RouteClient(e, (_, method) {
        if (method == 'hello') return {'protocolVersion': 1};
        if (method == 'sessions/send') return {'sessionId': 's', 'runId': 'r'};
        throw StateError('不应发起下载');
      }),
    );
    session.rememberUpload('draft', Uint8List.fromList(utf8.encode('abcdef')));
    await session.sendConversation(
      'p',
      '文件',
      attachmentIds: ['draft'],
      draftId: 'd',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AttachmentPage(
          session: session,
          sessionId: 's',
          turnId: 'r',
          item: file,
          index: 0,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('abcdef'), findsOneWidget);
    expect(find.text('保存文件'), findsOneWidget);
  });
  test('重建连接后离线打开已发送和已下载的文件，清理会话时删除缓存', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final cache = AttachmentCache(sampleProfile(), root: () async => dir);
    final session = DesktopSession(
      sampleProfile(),
      cache: cache,
      clientFactory: (e) => RouteClient(e, (_, method) {
        if (method == 'hello') return {'protocolVersion': 1};
        if (method == 'sessions/send') return {'sessionId': 's', 'runId': 'r'};
        return {'offset': 0, 'size': 6, 'data': 'Z2hpamts'};
      }),
    );
    session.rememberUpload('draft', Uint8List.fromList(utf8.encode('abcdef')));
    await session.sendConversation('p', '文件', attachmentIds: ['draft']);
    Future<String> fetch(DesktopSession s, String turn) async => utf8.decode(
      await s.readAttachment(
        's',
        turn,
        0,
        file,
        cancelled: () => false,
        progress: (_) {},
      ),
    );
    expect(await fetch(session, 'other'), 'ghijkl');
    session.dispose();
    final offline = DesktopSession(
      sampleProfile(),
      cache: cache,
      clientFactory: (_) => throw StateError('不应联网'),
    );
    expect(await fetch(offline, 'r'), 'abcdef');
    expect(await fetch(offline, 'other'), 'ghijkl');
    await cache.remove('s');
    expect(await cache.read('s', 'r', 0, 6), isNull);
  });
  test('旧连接未声明附件读取，桌面升级后仍能直接读取', () async {
    final session = DesktopSession(
      sampleProfile(),
      cache: AttachmentCache(
        sampleProfile(),
        root: () async => throw const FileSystemException('缓存不可用'),
      ),
      clientFactory: (e) => RouteClient(e, (_, method) {
        if (method == 'hello') return {'protocolVersion': 1};
        expect(method, 'attachments/read');
        return {'offset': 0, 'size': 6, 'data': 'YWJjZGVm'};
      }),
    );
    Future<Uint8List> fetch() => session.readAttachment(
      's',
      'r',
      0,
      file,
      cancelled: () => false,
      progress: (_) {},
    );
    await fetch();
    expect(utf8.decode(await fetch()), 'abcdef');
  });
  test('从电脑分块下载历史附件并校验偏移', () async {
    int calls = 0;
    final session = DesktopSession(
      sampleProfile(),
      cache: AttachmentCache(
        sampleProfile(),
        root: () async => throw const FileSystemException('缓存不可用'),
      ),
      clientFactory: (e) => RouteClient(e, (_, method) {
        if (method == 'hello') {
          return {
            'protocolVersion': 1,
            'methods': ['attachments/read'],
            'capabilities': ['attachment-read'],
          };
        }
        expect(method, 'attachments/read');
        return {
          'offset': calls == 0 ? 0 : 3,
          'size': 6,
          'data': calls++ == 0 ? 'YWJj' : 'ZGVm',
        };
      }),
    );
    Future<Uint8List> fetch() => session.readAttachment(
      's',
      'r',
      0,
      file,
      cancelled: () => false,
      progress: (_) {},
    );
    expect(utf8.decode(await fetch()), 'abcdef');
    await expectLater(fetch(), throwsFormatException);
  });
}
