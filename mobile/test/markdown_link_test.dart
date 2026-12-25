import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/link_opener.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const launcherChannel = MethodChannel('plugins.flutter.io/url_launcher');

  TestDefaultBinaryMessenger? messenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger()?.setMockMethodCallHandler(launcherChannel, null);
  });

  Widget host(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  testWidgets('不可选择的 Markdown（对话页）点击链接交给系统打开', (tester) async {
    final launched = <Object?>[];
    messenger()!.setMockMethodCallHandler(launcherChannel, (call) async {
      if (call.method == 'launch') {
        launched.add((call.arguments as Map)['url']);
        return true;
      }
      return null;
    });

    await tester.pumpWidget(
      host(
        SelectionArea(
          child: MarkdownBody(
            data: '详见 [项目首页](https://example.com/nioma) 。',
            onTapLink: (_, href, _) => openMarkdownLink(
              tester.element(find.byType(MarkdownBody)),
              href,
            ),
          ),
        ),
      ),
    );
    await tester.tapOnText(find.textRange.ofSubstring('项目首页'));
    await tester.pumpAndSettle();
    expect(launched, ['https://example.com/nioma']);
  });

  testWidgets('可选择的 Markdown（任务详情）点击链接同样生效', (tester) async {
    final launched = <Object?>[];
    messenger()!.setMockMethodCallHandler(launcherChannel, (call) async {
      if (call.method == 'launch') {
        launched.add((call.arguments as Map)['url']);
        return true;
      }
      return null;
    });

    await tester.pumpWidget(
      host(
        MarkdownBody(
          data: '[报告](https://example.com/report)',
          selectable: true,
          onTapLink: (_, href, _) => openMarkdownLink(
            tester.element(find.byType(MarkdownBody)),
            href,
          ),
        ),
      ),
    );
    await tester.tapAt(tester.getCenter(find.byType(SelectableText)));
    await tester.pumpAndSettle();
    expect(launched, ['https://example.com/report']);
  });

  testWidgets('不支持的协议给出提示且不调用系统打开', (tester) async {
    var called = 0;
    messenger()!.setMockMethodCallHandler(launcherChannel, (call) async {
      called++;
      return true;
    });

    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => openMarkdownLink(context, 'javascript:alert(1)'),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    expect(called, 0);
    expect(find.text('暂不支持打开该链接：javascript:alert(1)'), findsOneWidget);
  });

  testWidgets('系统拒绝打开时给出提示', (tester) async {
    messenger()!.setMockMethodCallHandler(launcherChannel, (call) async {
      return false;
    });

    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                openMarkdownLink(context, 'https://example.com/missing'),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    expect(find.text('无法打开链接'), findsOneWidget);
  });
}
