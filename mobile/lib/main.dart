import 'src/notifications.dart';
import 'package:flutter/material.dart';

import 'src/pages/home_page.dart';
import 'src/store.dart';
import 'src/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NiomaRemoteApp());
  listenForNotifications();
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
      home: home ?? HomePage(repository: repository),
    );
  }
}
