import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/debug_log.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/debug_page.dart';
import 'package:nioma_remote/src/signing.dart';
import 'package:nioma_remote/src/store.dart';

DesktopProfile sampleProfile() => DesktopProfile(
      id: 'rd-debug-1',
      label: '调试电脑',
      desktopFingerprint: 'desktop-fp',
      deviceName: 'Pixel',
      identitySeedB64: base64Encode(List<int>.filled(32, 1)),
      publicKeyB64: base64Encode(List<int>.filled(32, 2)),
      tlsPrivateKeyPem: 'PRIVATE KEY PEM',
      clientCertPem: 'CLIENT CERT PEM',
      endpoints: const [
        BridgeEndpoint(
          kind: 'lan',
          url: 'https://192.168.1.20:17892',
          certFingerprint: 'cert-fp',
        ),
      ],
      selectedEndpointUrl: 'https://192.168.1.20:17892',
      projects: const [RemoteProjectSummary(id: 'p1', name: '项目一')],
      permissions: const ['view', 'approve'],
      pairedAt: 1700000000000,
    );

void main() {
  tearDown(DebugLog.instance.clear);

  test('DebugLog keeps newest entries and caps at maxEntries', () {
    final log = DebugLog.instance;
    log.clear();
    for (var i = 0; i < 130; i += 1) {
      log.add(
        DebugLogEntry(
          at: 1700000000000 + i * 1000,
          host: '192.168.1.20',
          path: '/v1/rpc',
          method: 'm$i',
          ok: true,
          durationMs: i,
        ),
      );
    }
    expect(log.entries, hasLength(DebugLog.maxEntries));
    expect(log.entries.first.method, 'm129');
    expect(log.entries.last.method, 'm10');
    expect(log.entries.first.toLine(), contains('OK  m129 @ 192.168.1.20 129ms'));

    log.clear();
    expect(log.entries, isEmpty);
  });

  test('RemoteApiClient records failed requests without secrets', () async {
    final log = DebugLog.instance;
    log.clear();
    final identity = await DeviceIdentity.generate();
    final client = RemoteApiClient(baseUrl: 'https://127.0.0.1:1', certFingerprint: 'fp');
    await expectLater(
      client.rpc(
        identity: identity,
        deviceId: 'rd-1',
        method: 'hello',
        timeout: const Duration(seconds: 2),
      ),
      throwsA(isA<RemoteApiException>()),
    );
    final entries = log.entries;
    expect(entries, isNotEmpty);
    expect(entries.first.ok, isFalse);
    expect(entries.first.method, 'hello');
    expect(entries.first.host, '127.0.0.1');
    expect(entries.first.code, isNotNull);
    expect(entries.first.toLine(), contains('ERR hello @ 127.0.0.1'));
    // 诊断日志不含签名/密钥字段
    expect(entries.first.toLine(), isNot(contains('signature')));
  });

  testWidgets('debug page shows profile summary, logs and clears log', (tester) async {
    final repository = ProfileRepository(MemoryKeyValueStore());
    await repository.save(sampleProfile());
    final log = DebugLog.instance;
    log.clear();
    log.add(
      const DebugLogEntry(
        at: 1700000000000,
        host: '192.168.1.20',
        path: '/v1/rpc',
        method: 'hello',
        ok: true,
        durationMs: 12,
      ),
    );

    await tester.pumpWidget(MaterialApp(home: DebugPage(repository: repository)));
    await tester.pumpAndSettle();

    expect(find.text('调试诊断'), findsOneWidget);
    expect(find.textContaining('调试电脑'), findsOneWidget);
    expect(find.textContaining('192.168.1.20'), findsWidgets);
    expect(find.text('测试全部线路'), findsOneWidget);
    expect(find.text('连接线路（逐个测试 hello）'), findsOneWidget);
    expect(find.textContaining('最近请求日志'), findsOneWidget);
    expect(find.textContaining('OK  hello @ 192.168.1.20 12ms'), findsOneWidget);

    await tester.ensureVisible(find.text('清空'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('暂无请求日志；执行连接测试或返回桌面页操作后会出现。'), findsOneWidget);
  });
}
