import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/pages/settings_page.dart';
import 'package:nioma_remote/src/store.dart';

void main() {
  testWidgets('设置页提供发送测试通知，未开启通知时提示先开启', (tester) async {
    final repo = ProfileRepository(MemoryKeyValueStore());
    await tester.pumpWidget(MaterialApp(home: SettingsPage(repository: repo)));
    await tester.pumpAndSettle();

    expect(find.text('发送测试通知'), findsOneWidget);
    await tester.tap(find.text('发送测试通知'));
    await tester.pump();
    expect(find.text('请先开启消息通知'), findsOneWidget);
  });
}
