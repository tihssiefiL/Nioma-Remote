import 'dart:async';

import 'src/notifications.dart';
import 'package:flutter/material.dart';

import 'src/drafts.dart';
import 'src/pages/home_page.dart';
import 'src/store.dart';
import 'src/theme.dart';
import 'src/widgets/launch_splash.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 旧版 Keychain 项可访问性是 unlocked，锁屏后台读不到；启动时迁移为 first_unlock。
  try {
    await migrateKeychainAccessibility();
  } catch (_) {
    // 迁移失败不阻塞启动，下次启动会再试。
  }
  // 草稿在手机本地持久化：启动时读回再进入界面，避免恢复时覆盖用户已输入的文字。
  await DraftStore.instance.attach(const SecureKeyValueStore());
  runApp(const NiomaRemoteApp());
  listenForNotifications();
  // 用户之前开启了及时提醒且通知仍启用：冷启动时恢复前台服务与轮询。
  unawaited(
    TimelyNotifications.instance.resumeIfNeeded(const SecureKeyValueStore()),
  );
}

class NiomaRemoteApp extends StatelessWidget {
  const NiomaRemoteApp({super.key, this.repository, this.home});

  final ProfileRepository? repository;
  final Widget? home;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Nioma 远程',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      builder: (_, child) => LaunchSplash(child: child!),
      home: home ?? HomePage(repository: repository),
    );
  }
}
