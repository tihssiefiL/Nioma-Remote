import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/debug_log.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/debug_page.dart';
import 'package:nioma_remote/src/signing.dart';
import 'package:nioma_remote/src/store.dart';

const String kEndpoint = 'a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf';

DesktopProfile sampleProfile() => DesktopProfile(
  id: 'rd-debug-1',
  label: '调试电脑',
  desktopFingerprint: 'desktop-fp',
  deviceName: 'Pixel',
  publicKeyB64: base64Encode(List<int>.filled(32, 2)),
  endpoints: const [
    BridgeEndpoint(kind: 'iroh', endpointId: kEndpoint, ticket: 'ticket-debug'),
  ],
  selectedEndpointId: kEndpoint,
  projects: const [RemoteProjectSummary(id: 'p1', name: '项目一')],
  pairedAt: 1700000000000,
);

void main() {
  const channel = MethodChannel('com.nioma.remote/iroh');

  tearDown(() {
    DebugLog.instance.clear();
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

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
    expect(
      log.entries.first.toLine(),
      contains('OK  m129 @ 192.168.1.20 129ms'),
    );

    log.clear();
    expect(log.entries, isEmpty);
  });

  test('RemoteApiClient records failed requests without secrets', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final log = DebugLog.instance;
    log.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'publicKey') {
            return base64Encode(List<int>.filled(32, 2));
          }
          if (call.method == 'sign') return 'c2ln';
          throw PlatformException(code: 'IROH_ERROR', message: 'unreachable');
        });
    final identity = await DeviceIdentity.load();
    final client = RemoteApiClient(
      endpointId: kEndpoint,
      ticket: 'ticket-debug',
    );
    await expectLater(
      client.rpc(
        identity: identity,
        deviceId: 'rd-1',
        method: 'hello',
        timeout: const Duration(seconds: 2),
      ),
      throwsA(isA<RemoteTransportException>()),
    );
    final entries = log.entries;
    expect(entries, isNotEmpty);
    expect(entries.first.ok, isFalse);
    expect(entries.first.method, 'hello');
    expect(entries.first.host, kEndpoint.substring(0, 12));
    expect(entries.first.code, isNotNull);
    expect(
      entries.first.toLine(),
      contains('ERR hello @ ${kEndpoint.substring(0, 12)}'),
    );
    // 诊断日志不含签名/密钥字段
    expect(entries.first.toLine(), isNot(contains('signature')));
  });

  testWidgets('debug page shows iroh relay connection state', (tester) async {
    final repository = ProfileRepository(MemoryKeyValueStore());
    await repository.save(sampleProfile());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'relayStatus') {
            return [
              {
                'url': 'https://aps1-1.relay.n0.iroh.link./',
                'connected': false,
              },
            ];
          }
          return null;
        });
    await tester.pumpWidget(
      MaterialApp(home: DebugPage(repository: repository)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('aps1-1.relay.n0.iroh.link'), findsWidgets);
    expect(find.textContaining('未连接'), findsWidgets);
  });

  testWidgets('debug page shows profile summary, logs and clears log', (
    tester,
  ) async {
    final repository = ProfileRepository(MemoryKeyValueStore());
    await repository.save(sampleProfile());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => null);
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

    await tester.pumpWidget(
      MaterialApp(home: DebugPage(repository: repository)),
    );
    await tester.pumpAndSettle();

    expect(find.text('调试诊断'), findsOneWidget);
    expect(find.textContaining('调试电脑'), findsOneWidget);
    expect(find.textContaining('ticket-debug'), findsWidgets);
    expect(find.text('测试连接'), findsOneWidget);
    expect(find.text('Iroh 连接'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('OK  hello @ 192.168.1.20 12ms'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('最近请求日志'), findsOneWidget);
    expect(
      find.textContaining('OK  hello @ 192.168.1.20 12ms'),
      findsOneWidget,
    );

    await tester.scrollUntilVisible(
      find.text('清空'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('暂无请求日志；执行连接测试或返回桌面页操作后会出现。'), findsOneWidget);
  });
}
