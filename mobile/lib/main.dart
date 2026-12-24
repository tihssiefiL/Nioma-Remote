import 'dart:async';

import 'src/notifications.dart';
import 'package:flutter/material.dart';

import 'src/pages/home_page.dart';
import 'src/store.dart';
import 'src/theme.dart';
import 'src/widgets/launch_splash.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
