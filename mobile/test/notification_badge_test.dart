import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/notifications.dart';
import 'package:nioma_remote/src/store.dart';

Conversation _done(String id, String run) => Conversation({
  'id': id,
  'projectId': 'p1',
  'title': id,
  'lastRunId': run,
  'lastRunStatus': 'done',
  'updatedAt': 1,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const notifications = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );
  const badgeChannel = MethodChannel('com.nioma.remote/notifications');
  TestDefaultBinaryMessenger messenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger().setMockMethodCallHandler(notifications, null);
    messenger().setMockMethodCallHandler(badgeChannel, null);
  });

  test('后台通知累计 badgeNumber，清除后归零', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    IOSFlutterLocalNotificationsPlugin.registerWith();
    final store = MemoryKeyValueStore();
    await store.write('notification_enabled', '1');
    await store.write('notify_seen_d1', '[]');
    final shown = <Map<String, dynamic>>[];
    messenger().setMockMethodCallHandler(notifications, (call) async {
      if (call.method == 'initialize') return true;
      if (call.method == 'show') {
        shown.add(Map<String, dynamic>.from(call.arguments as Map));
        return null;
      }
      return null;
    });

    await notifyUpdates(
      store,
      'd1',
      const [],
      const [],
      ConversationList(items: [_done('s1', 'r1')]),
    );
    expect(shown, hasLength(1));
    expect(jsonEncode(shown.last), contains('"badgeNumber":1'));

    await notifyUpdates(
      store,
      'd1',
      const [],
      const [],
      ConversationList(items: [_done('s1', 'r1'), _done('s2', 'r2')]),
    );
    expect(shown, hasLength(2));
    expect(jsonEncode(shown.last), contains('"badgeNumber":2'));
    expect(await store.read('notify_badge'), '2');

    await clearNotificationBadge(store);
    expect(await store.read('notify_badge'), '0');
    debugDefaultTargetPlatformOverride = null;
  });
}
