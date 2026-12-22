import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:workmanager/workmanager.dart';
import 'conversation.dart';
import 'desktop_session.dart';
import 'models.dart';
import 'store.dart';

const _job = 'com.nioma.remote.refresh';
const _enabled = 'notification_enabled';
final _plugin = FlutterLocalNotificationsPlugin();

final tappedNotification = ValueNotifier<String?>(null);

Future<void> listenForNotifications() async {
  try {
    await _init();
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp == true) {
      tappedNotification.value = launch?.notificationResponse?.payload;
    }
  } catch (e) {
    debugPrint('无法初始化消息通知：$e');
  }
}

Future<void> _init() async {
  await _plugin.initialize(
    onDidReceiveNotificationResponse: (response) =>
        tappedNotification.value = response.payload,
    settings: const InitializationSettings(
      // 并排安装的调试版有独立 applicationId，资源仍来自原应用包。
      android: AndroidInitializationSettings(
        'com.nioma.nioma_remote:drawable/ic_notification',
      ),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ),
  );
}

@pragma('vm:entry-point')
void notificationDispatcher() {
  Workmanager().executeTask((_, _) async {
    const store = SecureKeyValueStore();
    if (!await notificationsEnabled(store)) return true;
    final profile = (await ProfileRepository(store).loadAll()).lastOrNull;
    if (profile == null) return true;
    final session = DesktopSession(profile);
    try {
      final (tasks, interactions, chats) = await (
        session.listTasks(limit: 100),
        session.listInteractions(),
        session.conversations(),
      ).wait;
      await notifyUpdates(store, profile.id, tasks, interactions, chats);
      return true;
    } catch (_) {
      return false;
    } finally {
      session.dispose();
    }
  });
}

Future<bool> notificationsEnabled(KeyValueStore store) async =>
    await store.read(_enabled) == '1';

Future<bool> setNotifications(KeyValueStore store, bool enable) async {
  await _init();
  await Workmanager().initialize(notificationDispatcher);
  if (!enable) {
    await store.write(_enabled, '0');
    await Workmanager().cancelByUniqueName(_job);
    await _plugin.cancelAll();
    return false;
  }
  final granted = Platform.isAndroid
      ? await _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.requestNotificationsPermission()
      : await _plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, sound: true, badge: true);
  if (granted != true) return false;
  await Workmanager().registerPeriodicTask(
    _job,
    _job,
    frequency: const Duration(minutes: 15),
    constraints: Constraints(networkType: NetworkType.connected),
  );
  await store.write(_enabled, '1');
  return true;
}

// 只保存事件标识，不在锁屏或通知缓存中暴露消息、命令、路径。
Set<String> notificationKeys(
  List<WorkerTask> tasks,
  List<RemoteInteractionEntry> interactions,
  ConversationList chats,
) => {
  for (final task in tasks)
    if (task.isTerminal) 't:${task.id}:${task.attempt}:${task.finishedAt}',
  for (final interaction in interactions) 'a:${interaction.id}',
  for (final c in chats.items)
    if (c.workerTaskId == null && c.pendingInteractionId != null)
      'p:${c.id}:${c.pendingInteractionId}',
  for (final chat in chats.items)
    if (chat.workerTaskId == null && chat.lastRunId != null)
      's:${chat.id}:${chat.lastRunId}',
};

Future<void> notifyUpdates(
  KeyValueStore store,
  String device,
  List<WorkerTask> tasks,
  List<RemoteInteractionEntry> interactions,
  ConversationList chats, {
  bool foreground = false,
}) async {
  if (!await notificationsEnabled(store)) return;
  final key = 'notify_seen_$device';
  final previous = await store.read(key);
  final known = previous == null
      ? <String>{}
      : (jsonDecode(previous) as List).cast<String>().toSet();
  final current = notificationKeys(tasks, interactions, chats);
  final fresh = current.difference(known);
  if (previous != null && fresh.isEmpty) return;
  if (previous == null) {
    fresh.removeWhere((e) => !e.startsWith('a:') && !e.startsWith('p:'));
  }
  // 前台界面自己在刷新列表，系统通知与界面重复，而且包括当前正在看的会话；
  // 只跳过弹出，已见事件照常写入，切到后台后不会把前台看过的积压事件补弹一遍。
  if (fresh.isNotEmpty && !foreground) {
    await _init();
    for (final item in fresh) {
      final kind = item[0];
      final interaction = kind == 'a'
          ? interactions.firstWhere((entry) => 'a:${entry.id}' == item)
          : null;
      final target = interaction != null
          ? (interaction.taskId ?? interaction.sessionId)
          : item.substring(2, item.lastIndexOf(':'));
      await _plugin.show(
        payload: jsonEncode([
          device,
          kind == 's' ||
                  kind == 'p' ||
                  (interaction != null && interaction.taskId == null)
              ? 'session'
              : 'task',
          target,
        ]),
        id: item.hashCode & 0x7fffffff,
        title: 'Nioma',
        body: switch (item[0]) {
          'p' => '项目对话有待确认的操作',
          'a' => '有新操作等待确认（审批 / 提问 / 方案）',
          's' => '项目对话有新回复',
          _ => '远程任务已结束，点按查看结果',
        },
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'nioma_updates',
            '消息与审批',
            importance: Importance.high,
            priority: Priority.high,
          ),
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentSound: true,
          ),
        ),
      );
    }
  }
  final merged = {...known.difference(current), ...current}.toList();
  await store.write(
    key,
    jsonEncode(
      merged.length > current.length + 600
          ? merged.sublist(merged.length - current.length - 600)
          : merged,
    ),
  );
}
