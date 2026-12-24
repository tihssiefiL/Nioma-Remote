import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/widgets/mobile_navigation.dart';

Widget tabs({bool reduce = false}) {
  int index = 0;
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
        child: StatefulBuilder(
          builder: (_, setState) => Scaffold(
            bottomNavigationBar: MobileNavigation(
              index: index,
              pending: 2,
              onSelect: (i) => setState(() => index = i),
            ),
            body: TabTransition(
              index: index,
              builder: (_, i) => ListView.builder(
                key: ValueKey('list$i'),
                itemCount: 100,
                itemExtent: 50,
                itemBuilder: (_, j) => Text('$i-$j'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('底栏不叠加水波纹和按压底色', (tester) async {
    await tester.pumpWidget(tabs());
    final buttons = tester.widgetList<InkWell>(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byType(InkWell),
      ),
    );
    expect(buttons, hasLength(3));
    for (final button in buttons) {
      expect(button.splashFactory, NoSplash.splashFactory);
      expect(button.highlightColor, Colors.transparent);
    }
  });

  testWidgets('指示器滑动，连续切换后保留各页的滚动位置', (tester) async {
    await tester.pumpWidget(tabs());
    final pill = find.byKey(const ValueKey('nav-pill'));
    final start = tester.getCenter(pill).dx;
    await tester.drag(find.byType(ListView), const Offset(0, -650));
    await tester.pumpAndSettle();
    final item = find.text('0-16');
    final before = tester.getTopLeft(item);
    await tester.tap(find.text('会话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 125));
    expect(tester.getCenter(pill).dx, inExclusiveRange(start, 400));
    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(find.text('工作台'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(pill).dx, closeTo(start, .1));
    expect(tester.getTopLeft(item), before);
    expect(find.byType(ListView), findsOneWidget);
  });
  testWidgets('减少动态效果时直接切到目标页', (tester) async {
    await tester.pumpWidget(tabs(reduce: true));
    await tester.tap(find.text('会话'));
    await tester.pump();
    await tester.pump();
    expect(find.text('1-0'), findsOneWidget);
    expect(find.text('0-0'), findsNothing);
    expect(
      tester.getCenter(find.byKey(const ValueKey('nav-pill'))).dx,
      closeTo(400, .1),
    );
  });
}
