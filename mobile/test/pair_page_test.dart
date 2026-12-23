import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/pages/pair_page.dart';
import 'package:nioma_remote/src/store.dart';

import 'debug_test.dart' show kEndpoint, sampleProfile;

PairingQr _qr() => PairingQr.parse(
  jsonEncode({
    'v': 1,
    'sessionId': 'rp-test',
    'code': 'code',
    'desktopFingerprint': 'desktop-fp',
    'nonce': 'nonce',
    'expiresAt': DateTime.now()
        .add(const Duration(minutes: 5))
        .millisecondsSinceEpoch,
    'endpoints': [
      {'kind': 'iroh', 'endpointId': kEndpoint, 'ticket': 'ticket-test'},
    ],
  }),
)!;

void main() {
  testWidgets('blocks re-pairing a computer already saved on this phone', (
    tester,
  ) async {
    final repo = ProfileRepository(MemoryKeyValueStore());
    await repo.save(sampleProfile());
    await tester.pumpWidget(
      MaterialApp(
        home: PairPage(
          repository: repo,
          initialPayload: _qr().raw,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始配对'));
    await tester.pumpAndSettle();

    expect(find.textContaining('这台电脑已配对'), findsOneWidget);
    expect((await repo.loadAll()).length, 1);
  });

  testWidgets('rejects a pairing code without an iroh endpoint', (
    tester,
  ) async {
    final payload = jsonEncode({
      'v': 1,
      'sessionId': 'rp-none',
      'code': 'code',
      'desktopFingerprint': 'desktop-fp',
      'nonce': 'nonce',
      'expiresAt': DateTime.now()
          .add(const Duration(minutes: 5))
          .millisecondsSinceEpoch,
      'endpoints': [
        {'kind': 'tailscale', 'url': 'https://100.70.1.1:17892', 'certFingerprint': 'fp'},
      ],
    });
    final repo = ProfileRepository(MemoryKeyValueStore());
    await tester.pumpWidget(
      MaterialApp(home: PairPage(repository: repo, initialPayload: payload)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('配对码缺少连接地址'), findsOneWidget);
  });
}
