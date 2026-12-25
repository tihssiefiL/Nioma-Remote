import 'conversation_cache.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:workmanager/workmanager.dart';

import 'conversation.dart';
import 'desktop_session.dart';
import 'models.dart';
import 'store.dart';

const _job = 'com.nioma.remote.refresh';
const _enabled = 'notification_enabled';
const _modeKey = 'notify_mode';
const _lastOkKey = 'notify_last_ok';
const _lastErrorKey = 'notify_last_error';
const _timelyHeartbeatKey = 'notify_timely_heartbeat';
const _badgeKey = 'notify_badge';

/// 清除 iOS 应用图标角标（Android 角标由系统按活动通知自动计数）。
const _badgeChannel = MethodChannel('com.nioma.remote/notifications');

/// 最小化应用到后台（测试通知用，模拟真实的后台通知场景）。
const _deviceChannel = MethodChannel('com.nioma.remote/device');

/// 及时提醒（Android 前台服务）的状态通道：只负责常驻通知与保活，不做网络请求。
const _timelyChannel = MethodChannel('com.nioma.remote/timely');

final _plugin = FlutterLocalNotificationsPlugin();

/// 点击通知时写入的载荷（`[deviceId, kind, targetId, sessionId?]`）。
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

/* ------------------------------ 通知事件模型 ------------------------------ */

/// 一条可提醒的事件：稳定标识 + 类别 + 跳转目标。
///
/// 标识由「类别 + 对象 + 运行轮次/尝试次数」组成，不含消息正文；锁屏只展示通用提示。
class NotificationEvent {
  final String key;
  final String category;
  final String targetKind;
  final String targetId;
  final String? sessionId;

  const NotificationEvent({
    required this.key,
    required this.category,
    required this.targetKind,
    required this.targetId,
    this.sessionId,
  });

  bool get isPending =>
      category == 'approval' || category == 'ask_user' || category == 'plan';

  String get body => switch (category) {
    'approval' => '有操作等待确认',
    'ask_user' => '电脑端有问题等你回答',
    'plan' => '有执行方案等待确认',
    'failed' => '回复或任务失败，点按查看结果',
    'stopped' => '回复或任务已停止',
    'success' => '回复或任务已完成',
    _ => '项目对话有新回复',
  };

  /// 通知载荷：电脑、目标类别与目标 id；不含任何消息内容。
  String payload(String deviceId) => jsonEncode([
    deviceId,
    targetKind,
    targetId,
    if (sessionId != null) sessionId,
  ]);
}

/// 解析通知载荷（兼容旧格式 `[device, 'session'|'task', target]`）。
class NotificationTarget {
  final String deviceId;
  final String kind; // session | task | pending
  final String targetId;
  final String? sessionId;

  const NotificationTarget({
    required this.deviceId,
    required this.kind,
    required this.targetId,
    this.sessionId,
  });

  static NotificationTarget? parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return null;
    }
    if (decoded is! List || decoded.length < 3) return null;
    final device = decoded[0];
    final kind = decoded[1];
    final target = decoded[2];
    if (device is! String || kind is! String || target is! String) return null;
    if (kind != 'session' && kind != 'task' && kind != 'pending') return null;
    final sessionId = decoded.length > 3 && decoded[3] is String
        ? decoded[3] as String
        : null;
    return NotificationTarget(
      deviceId: device,
      kind: kind,
      targetId: target,
      sessionId: sessionId,
    );
  }
}

String _categoryForRunStatus(String? status) => switch (status) {
  'failed' => 'failed',
  'stopped' || 'interrupted' => 'stopped',
  'done' => 'success',
  _ => 'reply',
};

String _categoryForTaskStatus(String status) => switch (status) {
  'completed' => 'success',
  'cancelled' => 'stopped',
  _ => 'failed',
};

/// 从任务、待处理交互与会话列表推导可提醒事件。
///
/// - 交互按 `kind` 区分审批 / 提问 / 方案；Worker 任务交互定位到任务，对话交互定位到待处理卡片；
/// - 普通会话按 `lastRunId` 对应轮次的真实终态（`lastRunStatus`）判断，旧电脑退回「有新回复」；
/// - Worker 任务按任务与尝试次数判断终态；Worker 会话不再重复提醒，避免同一任务两条通知；
/// - 同一待处理交互同时出现在交互列表与会话摘要里时只保留交互事件。
List<NotificationEvent> notificationEvents(
  List<WorkerTask> tasks,
  List<RemoteInteractionEntry> interactions,
  ConversationList chats,
) {
  final events = <NotificationEvent>[];
  final interactionIds = {for (final entry in interactions) entry.id};

  for (final entry in interactions) {
    final category = entry.kind == 'approval' ||
            entry.kind == 'ask_user' ||
            entry.kind == 'plan'
        ? entry.kind
        : 'approval';
    if (entry.taskId != null) {
      events.add(
        NotificationEvent(
          key: 'i:$category:task:${entry.taskId}:${entry.id}',
          category: category,
          targetKind: 'task',
          targetId: entry.taskId!,
          sessionId: entry.sessionId.isEmpty ? null : entry.sessionId,
        ),
      );
    } else {
      events.add(
        NotificationEvent(
          key: 'i:$category:session:${entry.sessionId}:${entry.id}',
          category: category,
          targetKind: 'pending',
          targetId: entry.id,
          sessionId: entry.sessionId.isEmpty ? null : entry.sessionId,
        ),
      );
    }
  }

  for (final chat in chats.items) {
    // Worker 任务由任务列表提醒，避免同一任务两条通知。
    if (chat.workerTaskId != null) continue;
    if (chat.pendingInteractionId != null) {
      // 交互列表里已有同一待处理项：只保留交互事件，不重复提醒。
      if (interactionIds.contains(chat.pendingInteractionId)) continue;
      // 会话摘要显示有待处理项但交互列表里没有（旧电脑或列表滞后）：仍提醒待处理卡片。
      events.add(
        NotificationEvent(
          key: 'p:${chat.id}:${chat.pendingInteractionId}',
          category: 'approval',
          targetKind: 'pending',
          targetId: chat.pendingInteractionId!,
          sessionId: chat.id,
        ),
      );
    }
    final runId = chat.lastRunId;
    if (runId == null || runId.isEmpty) continue;
    final category = _categoryForRunStatus(chat.lastRunStatus);
    events.add(
      NotificationEvent(
        key: 's:${chat.id}:$runId:${chat.lastRunStatus ?? 'reply'}',
        category: category,
        targetKind: 'session',
        targetId: chat.id,
      ),
    );
  }

  for (final task in tasks) {
    if (!task.isTerminal) continue;
    events.add(
      NotificationEvent(
        key: 't:${task.id}:${task.attempt}:${task.status}',
        category: _categoryForTaskStatus(task.status),
        targetKind: 'task',
        targetId: task.id,
      ),
    );
  }
  return events;
}

/// 兼容旧调用：只返回事件标识集合。
Set<String> notificationKeys(
  List<WorkerTask> tasks,
  List<RemoteInteractionEntry> interactions,
  ConversationList chats,
) => {for (final event in notificationEvents(tasks, interactions, chats)) event.key};

@pragma('vm:entry-point')
void notificationDispatcher() {
  Workmanager().executeTask((_, _) async {
    const store = SecureKeyValueStore();
    if (!await notificationsEnabled(store)) return true;
    // 及时提醒服务正在轮询时，周期任务不再重复请求。
    final heartbeat = int.tryParse(await store.read(_timelyHeartbeatKey) ?? '');
    if (heartbeat != null &&
        DateTime.now().millisecondsSinceEpoch - heartbeat < 30000) {
      return true;
    }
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
      await ConversationCache(store, profile).sync(session, chats);
      await store.write(_lastOkKey, '${DateTime.now().millisecondsSinceEpoch}');
      await store.write(_lastErrorKey, '');
      return true;
    } catch (e) {
      await store.write(_lastErrorKey, '周期检查失败：$e');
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
    await TimelyNotifications.instance.stop(store);
    await Workmanager().cancelByUniqueName(_job);
    await _plugin.cancelAll();
    await clearNotificationBadge(store);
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
  // 15 分钟周期检查始终保留作为兜底；系统可能延迟。
  await Workmanager().registerPeriodicTask(
    _job,
    _job,
    frequency: const Duration(minutes: 15),
    constraints: Constraints(networkType: NetworkType.connected),
  );
  await store.write(_enabled, '1');
  if (await store.read(_modeKey) == null) {
    await store.write(_modeKey, 'periodic');
  }
  return true;
}

/// 设置页展示的通知状态：权限、当前模式、最近成功检查与失败原因。
class NotificationStatus {
  final bool enabled;
  final bool permissionGranted;
  final String mode; // off | periodic | timely
  final int? lastOkAt;
  final String? lastError;
  final bool timelySupported;

  const NotificationStatus({
    required this.enabled,
    required this.permissionGranted,
    required this.mode,
    this.lastOkAt,
    this.lastError,
    this.timelySupported = false,
  });

  String get modeLabel => switch (mode) {
    'timely' => '及时提醒（前台服务，约 6 秒检查）',
    'periodic' => '周期检查（约 15 分钟，系统可能延迟）',
    _ => '未开启',
  };
}

Future<NotificationStatus> notificationStatus(KeyValueStore store) async {
  final enabled = await notificationsEnabled(store);
  final mode = enabled ? (await store.read(_modeKey) ?? 'periodic') : 'off';
  final granted = await _notificationPermissionGranted();
  return NotificationStatus(
    enabled: enabled,
    permissionGranted: granted,
    mode: mode,
    lastOkAt: int.tryParse(await store.read(_lastOkKey) ?? ''),
    lastError: (await store.read(_lastErrorKey) ?? '').isEmpty
        ? null
        : await store.read(_lastErrorKey),
    timelySupported: Platform.isAndroid,
  );
}

NotificationDetails _notificationDetails({int? badgeNumber}) =>
    NotificationDetails(
      android: const AndroidNotificationDetails(
        'nioma_updates',
        '消息与审批',
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentSound: true,
        badgeNumber: badgeNumber,
      ),
    );

/// App 回到前台 / 打开后清零 iOS 角标（与 Android 打开应用后角标消失的习惯一致）。
Future<void> clearNotificationBadge(KeyValueStore store) async {
  await store.write(_badgeKey, '0');
  if (!Platform.isIOS) return;
  try {
    await _badgeChannel.invokeMethod<void>('setBadge', {'count': 0});
  } catch (_) {
    // 原生通道缺失或旧版本时忽略。
  }
}

Future<bool> _notificationPermissionGranted() async {
  try {
    if (Platform.isAndroid) {
      return await _plugin
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.areNotificationsEnabled() ??
          false;
    }
    if (Platform.isIOS) {
      final permissions = await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.checkPermissions();
      return permissions?.isEnabled ?? false;
    }
  } catch (_) {
    return false;
  }
  return false;
}

bool _minimizing = false;

/// 把应用最小化到后台（测试通知用）。
Future<void> _minimizeApp() async {
  if (_minimizing) return;
  _minimizing = true;
  try {
    await _deviceChannel.invokeMethod<void>('minimize');
  } catch (_) {
    // 平台不支持时忽略，通知仍会在前台弹出。
  }
}

/// 设置页「发送测试通知」：先把应用切到后台，延迟 1 秒再弹本地通知，
/// 模拟真实的「后台收到消息提醒」场景（也顺带验证角标）。
/// 返回 null 表示已安排发送；否则返回提示原因。
Future<String?> sendTestNotification(KeyValueStore store) async {
  if (!await notificationsEnabled(store)) return '请先开启消息通知';
  try {
    await _init();
    if (!await _notificationPermissionGranted()) {
      return '请在系统设置中允许 Nioma 发送通知';
    }
    var badge = int.tryParse(await store.read(_badgeKey) ?? '') ?? 0;
    badge += 1;
    await store.write(_badgeKey, '$badge');
    if (Platform.isIOS) {
      // iOS 切到后台后 Dart 定时器可能随进程挂起，交给系统按 1 秒间隔触发。
      await _badgeChannel.invokeMethod<void>('scheduleTest', {
        'delaySeconds': 1,
        'title': 'Nioma',
        'body': '测试通知：消息提醒已可用',
        'payload': 'test',
        'badgeNumber': badge,
      });
      await _minimizeApp();
    } else {
      await _minimizeApp();
      await Future<void>.delayed(const Duration(seconds: 1));
      await _plugin.show(
        payload: 'test',
        id: DateTime.now().millisecondsSinceEpoch & 0x7fffffff,
        title: 'Nioma',
        body: '测试通知：消息提醒已可用',
        notificationDetails: _notificationDetails(badgeNumber: badge),
      );
    }
    return null;
  } catch (e) {
    return '发送测试通知失败：$e';
  } finally {
    _minimizing = false;
  }
}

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
  final events = notificationEvents(tasks, interactions, chats);
  final current = events.map((event) => event.key).toSet();
  var fresh = events.where((event) => !known.contains(event.key)).toList();
  if (previous == null) {
    // 首次启用只提醒仍待处理的事项，不重放历史完成/回复。
    fresh = fresh.where((event) => event.isPending).toList();
  }
  // 前台界面自己在刷新列表，系统通知与界面重复，而且包括当前正在看的会话；
  // 只跳过弹出，已见事件照常写入，切到后台后不会把前台看过的积压事件补弹一遍。
  if (fresh.isNotEmpty && !foreground) {
    await _init();
    var badge = int.tryParse(await store.read(_badgeKey) ?? '') ?? 0;
    for (final event in fresh) {
      badge += 1;
      await _plugin.show(
        payload: event.payload(device),
        id: event.key.hashCode & 0x7fffffff,
        title: 'Nioma',
        body: event.body,
        notificationDetails: _notificationDetails(badgeNumber: badge),
      );
    }
    await store.write(_badgeKey, '$badge');
  }
  // 已见集合只增不减（有界）：刷新、分页或重连后同一事件不会再次弹出。
  final merged = [...known, ...current.where((k) => !known.contains(k))];
  final bounded = merged.length > 800 ? merged.sublist(merged.length - 800) : merged;
  await store.write(key, jsonEncode(bounded));
}

/* --------------------------- 及时提醒（Android） --------------------------- */

/// 及时提醒：Android 前台服务保持进程存活 + Dart 侧轻量轮询。
///
/// 轮询轻量状态，仅为已缓存且有更新的会话补拉正文，断线退避；前台服务被系统停止后
/// 不再继续请求。服务本身不做网络请求，也不收集任何内容。
class TimelyNotifications {
  TimelyNotifications._();
  static final TimelyNotifications instance = TimelyNotifications._();

  Timer? _timer;
  KeyValueStore? _store;
  bool _polling = false;
  int _failures = 0;

  Future<bool> _channel(String method) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _timelyChannel.invokeMethod<bool>(method) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> supported() async => await _channel('isSupported');
  Future<bool> running() async => await _channel('isRunning');

  /// 由用户在设置页前台主动开启：启动常驻通知服务并开始轻量轮询。
  Future<bool> start(KeyValueStore store) async {
    if (!Platform.isAndroid) return false;
    if (!await notificationsEnabled(store)) return false;
    final started = await _channel('start');
    if (!started) return false;
    _store = store;
    await store.write(_modeKey, 'timely');
    _failures = 0;
    _schedule(const Duration(seconds: 3));
    return true;
  }

  Future<void> stop(KeyValueStore store) async {
    _timer?.cancel();
    _timer = null;
    _store = null;
    await _channel('stop');
    if (await notificationsEnabled(store)) {
      await store.write(_modeKey, 'periodic');
    }
  }

  /// 冷启动时恢复：用户之前开了及时提醒且通知仍启用，则重新启动服务与轮询。
  Future<void> resumeIfNeeded(KeyValueStore store) async {
    if (!Platform.isAndroid) return;
    if (!await notificationsEnabled(store)) return;
    if (await store.read(_modeKey) != 'timely') return;
    await start(store);
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, _poll);
  }

  Future<void> _poll() async {
    final store = _store;
    if (store == null) return;
    if (_polling) {
      _schedule(const Duration(seconds: 2));
      return;
    }
    _polling = true;
    try {
      if (!await notificationsEnabled(store)) {
        await stop(store);
        return;
      }
      if (!await running()) {
        // 前台服务被系统停止：不再请求，等待用户重新开启。
        _schedule(const Duration(seconds: 30));
        return;
      }
      final profile = (await ProfileRepository(store).loadAll()).lastOrNull;
      if (profile == null) {
        _schedule(const Duration(seconds: 15));
        return;
      }
      final session = DesktopSession(profile);
      try {
        final (tasks, interactions, chats) = await (
          session.listTasks(limit: 100),
          session.listInteractions(),
          session.conversations(),
        ).wait;
        await notifyUpdates(store, profile.id, tasks, interactions, chats);
        await ConversationCache(store, profile).sync(session, chats);
        final now = DateTime.now().millisecondsSinceEpoch;
        await store.write(_lastOkKey, '$now');
        await store.write(_timelyHeartbeatKey, '$now');
        await store.write(_lastErrorKey, '');
        _failures = 0;
        _schedule(const Duration(seconds: 6));
      } finally {
        session.dispose();
      }
    } catch (e) {
      _failures += 1;
      await store.write(_lastErrorKey, '及时提醒失败：$e');
      // 失败退避上限 24 秒：息屏重连恢复后尽快补上通知（超过 10 秒目标也要尽快送达）。
      final seconds = (6 * _failures).clamp(6, 24);
      _schedule(Duration(seconds: seconds));
    } finally {
      _polling = false;
    }
  }
}
