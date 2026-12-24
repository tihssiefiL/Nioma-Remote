import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/widgets/launch_splash.dart';

void main() {
  testWidgets('启动时并行加载首页，淡出后不重播', (tester) async {
    final key = GlobalKey();
    Widget app() => MaterialApp(
      builder: (_, child) => LaunchSplash(child: child!),
      home: Scaffold(key: key, body: const Text('首页')),
    );
    await tester.pumpWidget(app());
    final state = key.currentState;
    expect(find.text('NIOMA'), findsOneWidget);
    expect(find.text('首页'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1450));
    await tester.pumpWidget(app());
    expect(find.text('NIOMA'), findsNothing);
    expect(key.currentState, same(state));
  });
  testWidgets('减少动态效果时直接展示首页', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: LaunchSplash(child: Text('首页')),
        ),
      ),
    );
    expect(find.text('NIOMA'), findsNothing);
    await tester.pumpAndSettle();
  });
}
