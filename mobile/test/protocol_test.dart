import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/signing.dart';
import 'package:nioma_remote/src/store.dart';

void main() {
  group('stableStringify / remote signing payload', () {
    test('matches the TypeScript protocol implementation (hello)', () {
      const expected =
          r'{"deviceId":"rd-abc","issuedAt":1766200000000,"method":"hello","params":null,"requestId":"req-1"}';
      expect(
        remoteSigningPayload(
          requestId: 'req-1',
          deviceId: 'rd-abc',
          method: 'hello',
          params: null,
          issuedAt: 1766200000000,
        ),
        expected,
      );
    });

    test('matches the TypeScript protocol implementation (tasks/submit with unicode/escapes)', () {
      const expected =
          r'{"deviceId":"rd-abc","issuedAt":1766200000123,"method":"tasks/submit","params":{"acceptanceCriteria":["检查 A","检查 B"],"description":"第一行\n第二行 \"引号\" \\反斜杠 😀","expiresAt":1766200600000,"projectId":"p1","requestId":"sub-1","title":"只读检查"},"requestId":"sub-1"}';
      final payload = remoteSigningPayload(
        requestId: 'sub-1',
        deviceId: 'rd-abc',
        method: 'tasks/submit',
        params: {
          'requestId': 'sub-1',
          'projectId': 'p1',
          'title': '只读检查',
          'description': '第一行\n第二行 "引号" \\反斜杠 😀',
          'acceptanceCriteria': ['检查 A', '检查 B'],
          'expiresAt': 1766200600000,
        },
        issuedAt: 1766200000123,
      );
      expect(payload, expected);
    });

    test('matches the TypeScript protocol implementation (interactions/respond)', () {
      expect(
        remoteSigningPayload(
          requestId: 'req-2',
          deviceId: 'rd-abc',
          method: 'interactions/respond',
          params: {
            'interactionId': 'int-1',
            'kind': 'approval',
            'decision': 'approve',
          },
          issuedAt: 1766200000456,
        ),
        r'{"deviceId":"rd-abc","issuedAt":1766200000456,"method":"interactions/respond","params":{"decision":"approve","interactionId":"int-1","kind":"approval"},"requestId":"req-2"}',
      );
    });

    test('escapes control characters like JSON.stringify', () {
      expect(stableStringify({'s': '\u0001\t\b\f\r'}), r'{"s":"\u0001\t\b\f\r"}');
    });

    test('sorts nested keys and keeps array order', () {
      expect(
        stableStringify({
          'b': 1,
          'a': [
            {'z': 1, 'y': 2},
          ],
        }),
        '{"a":[{"y":2,"z":1}],"b":1}',
      );
    });
  });

  group('iroh device identity', () {
    const channel = MethodChannel('com.nioma.remote/iroh');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('signs the canonical payload through the native iroh bridge', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'publicKey') {
              return base64Encode(List<int>.filled(32, 7));
            }
            if (call.method == 'sign') return 'c2lnbmF0dXJl';
            return null;
          });
      final identity = await DeviceIdentity.load();
      expect(base64Decode(identity.publicKeyB64), hasLength(32));
      const payload =
          r'{"deviceId":"rd-abc","issuedAt":1766200000000,"method":"hello","params":null,"requestId":"req-1"}';
      expect(await identity.signBase64(payload), 'c2lnbmF0dXJl');
      expect(calls.last.method, 'sign');
      expect(
        calls.last.arguments['payload'],
        base64Encode(utf8.encode(payload)),
      );
    });
  });

  group('pairing payload and models', () {
    test('parses a pairing payload and drops invalid endpoints', () {
      final expiresAt = DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch;
      final payload = jsonEncode({
        'v': 1,
        'sessionId': 'rp-1',
        'code': 'code-1',
        'desktopFingerprint': 'desktop-fp',
        'nonce': 'nonce-1',
        'expiresAt': expiresAt,
        'endpoints': [
          {'kind': 'iroh', 'endpointId': 'a' * 64, 'ticket': 'ticket-1'},
          {'kind': 'weird', 'endpointId': 'b' * 64, 'ticket': 't'},
          {'kind': 'lan', 'url': 'https://192.168.1.20:17892', 'certFingerprint': 'fp'},
          {'kind': 'iroh', 'endpointId': 'c' * 64, 'ticket': ''},
        ],
      });
      final qr = PairingQr.parse(payload)!;
      expect(qr.sessionId, 'rp-1');
      expect(qr.desktopFingerprint, 'desktop-fp');
      expect(qr.endpoints, hasLength(1));
      expect(qr.endpoints.single.kindLabel, 'Iroh');
      expect(qr.endpoints.single.endpointId, 'a' * 64);
      expect(qr.endpoints.single.ticket, 'ticket-1');
      expect(qr.expired, isFalse);
      expect(PairingQr.parse('not json'), isNull);
      expect(PairingQr.parse('{"v":2}'), isNull);

      final expired = PairingQr.parse(jsonEncode({
        'v': 1,
        'sessionId': 'rp-2',
        'code': 'c',
        'desktopFingerprint': 'fp',
        'nonce': 'n',
        'expiresAt': DateTime.now().subtract(const Duration(seconds: 1)).millisecondsSinceEpoch,
      }))!;
      expect(expired.expired, isTrue);
      expect(expired.endpoints, isEmpty);
    });

    test('parses pairing status / tasks / approvals', () {
      final approved = PairStatus.fromResult({
        'status': 'approved',
        'device': {
          'id': 'rd-1',
          'name': 'Pixel',
          // 旧版桌面可能附带项目/权限字段：新客户端忽略，配对即共享全部项目。
          'projectIds': ['p1'],
          'permissions': ['view', 'approve'],
        },
      });
      expect(approved.isApproved, isTrue);
      expect(approved.device?.id, 'rd-1');
      expect(approved.device?.name, 'Pixel');
      expect(PairStatus.fromResult({'status': 'pending'}).isPending, isTrue);

      final task = WorkerTask.fromJson({
        'id': 'wt-1',
        'projectId': 'p1',
        'input': {
          'projectId': 'p1',
          'title': '只读检查',
          'description': '说明',
          'acceptanceCriteria': ['标准 A'],
          'mode': 'readonly',
        },
        'status': 'waiting_approval',
        'attempt': 2,
        'createdAt': 1000,
        'awaitingApproval': {'tool': 'bash', 'ruleTitle': '递归删除', 'at': 1100},
        'result': {
          'summary': '完成',
          'changedFiles': ['a.txt'],
          'verification': [
            {'name': 'test', 'status': 'passed', 'detail': 'bun test'},
          ],
          'durationSeconds': 12,
          'usage': {'inputTokens': 10, 'outputTokens': 20},
        },
      });
      expect(task.id, 'wt-1');
      expect(task.statusLabel, '等待审批');
      expect(task.isTerminal, isFalse);
      expect(task.input.mode, 'readonly');
      expect(task.awaitingApproval?.ruleTitle, '递归删除');
      expect(task.result?.verification.single.name, 'test');
      expect(task.result?.outputTokens, 20);

      final entry = RemoteInteractionEntry.fromJson({
        'id': 'int-1',
        'kind': 'approval',
        'sessionId': 's-1',
        'runId': 'run-1',
        'ruleId': 'sudo',
        'ruleTitle': '管理员权限命令',
        'command': 'sudo rm -rf /tmp/x',
        'cwd': '/tmp/p1',
        'risk': 'high',
        'canApprove': true,
        'canReject': true,
        'requiresLongPress': true,
        'note': '高危',
        'taskId': 'wt-1',
        'taskTitle': '任务',
        'projectId': 'p1',
        'toolName': 'bash',
        'preview': ['将删除 /tmp/x'],
        'expiresAt': 999,
      });
      expect(entry.isApproval, isTrue);
      expect(entry.riskLabel, '高危');
      expect(entry.requiresLongPress, isTrue);
      expect(entry.command, 'sudo rm -rf /tmp/x');

      final ask = RemoteInteractionEntry.fromJson({
        'id': 'int-q',
        'kind': 'ask_user',
        'sessionId': 's-1',
        'runId': 'run-1',
        'projectId': 'p1',
        'expiresAt': 999,
        'questions': [
          {
            'id': 'q1',
            'header': '框架',
            'question': '用哪个框架？',
            'options': [
              {'label': 'Vue'},
              {'label': 'React', 'description': '推荐'},
            ],
            'multiple': false,
            'allowCustom': true,
          },
        ],
      });
      expect(ask.isAskUser, isTrue);
      expect(ask.questions.single.options.map((o) => o.label), ['Vue', 'React']);
      expect(ask.questions.single.allowCustom, isTrue);

      final plan = RemoteInteractionEntry.fromJson({
        'id': 'int-p',
        'kind': 'plan',
        'sessionId': 's-1',
        'runId': 'run-1',
        'projectId': 'p1',
        'expiresAt': 999,
        'goal': '给设置页加开关',
        'steps': ['读结构', '加开关'],
        'scope': ['src/settings.tsx'],
        'verification': ['bun run test'],
        'risks': ['改错保存逻辑'],
      });
      expect(plan.isPlan, isTrue);
      expect(plan.goal, '给设置页加开关');
      expect(plan.steps, ['读结构', '加开关']);
      expect(plan.risks, ['改错保存逻辑']);

      final decided = RemoteInteractionRespondResult.fromJson({
        'interactionId': 'int-1',
        'kind': 'approval',
        'decision': 'approve',
        'accepted': true,
        'taskId': 'wt-1',
        'taskStatus': 'running',
      });
      expect(decided.accepted, isTrue);
      expect(decided.decision, 'approve');
      expect(decided.taskStatus, 'running');
    });
  });

  group('task progress model', () {
    test('parses live progress and phase labels', () {
      final progress = RemoteTaskProgress.fromJson({
        'taskId': 'wt-1',
        'status': 'running',
        'phase': 'tool',
        'text': '正在读取配置',
        'thinking': '先看 package.json',
        'activeTool': 'read',
        'steps': [
          {'name': 'bash', 'status': 'ok'},
          {'name': 'read', 'status': 'running'},
        ],
        'updatedAt': 123,
      });
      expect(progress.phaseLabel, '正在调用工具：read');
      expect(progress.text, '正在读取配置');
      expect(progress.thinking, '先看 package.json');
      expect(progress.steps.map((step) => step.name).toList(), ['bash', 'read']);

      final thinking = RemoteTaskProgress.fromJson({
        'taskId': 'wt-1',
        'status': 'running',
        'phase': 'thinking',
        'text': '',
        'steps': [],
        'updatedAt': 1,
      });
      expect(thinking.phaseLabel, '正在思考…');
      expect(thinking.thinking, isNull);
    });
  });

  group('profile repository', () {
    DesktopProfile sample() => DesktopProfile(
          id: 'rd-1',
          label: '电脑 desktop',
          desktopFingerprint: 'desktop-fp',
          deviceName: 'Pixel',
          publicKeyB64: 'pub',
          endpoints: [
            BridgeEndpoint(kind: 'iroh', endpointId: 'a' * 64, ticket: 'ticket-a'),
            BridgeEndpoint(kind: 'iroh', endpointId: 'b' * 64, ticket: 'ticket-b'),
          ],
          selectedEndpointId: 'a' * 64,
          projects: [RemoteProjectSummary(id: 'p1', name: '项目一')],
          pairedAt: 123,
        );

    test('round-trips profiles in the secure store abstraction', () async {
      final store = MemoryKeyValueStore();
      final repo = ProfileRepository(store);
      await repo.save(sample());
      final loaded = await repo.loadAll();
      expect(loaded, hasLength(1));
      expect(loaded.single.label, '电脑 desktop');
      expect(loaded.single.selectedEndpoint?.endpointId, 'a' * 64);
      expect(loaded.single.selectedEndpoint?.ticket, 'ticket-a');
      expect(loaded.single.projectName('p1'), '项目一');
      expect(loaded.single.endpoints, hasLength(2));

      // 更新同 id 档案不会重复
      await repo.save(loaded.single.copyWith(selectedEndpointId: 'b' * 64));
      final updated = await repo.loadAll();
      expect(updated, hasLength(1));
      expect(updated.single.selectedEndpoint?.endpointId, 'b' * 64);

      await repo.remove('rd-1');
      expect(await repo.loadAll(), isEmpty);
    });

    test('ignores corrupt stored JSON', () {
      expect(decodeProfiles('bad'), isEmpty);
      expect(decodeProfiles('[{"id":"rd-1"}]'), isEmpty);
    });
  });
}
