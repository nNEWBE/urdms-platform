import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/agent_bridge.dart';
import 'core/api.dart';
import 'core/live.dart';
import 'ui/device_mode_page.dart';
import 'ui/login_page.dart';
import 'ui/shell.dart';
import 'ui/splash.dart';
import 'ui/theme.dart';

final themeMode = ValueNotifier<ThemeMode>(ThemeMode.dark);
final navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final p = await SharedPreferences.getInstance();
  themeMode.value = (p.getString('theme') ?? 'dark') == 'light' ? ThemeMode.light : ThemeMode.dark;
  await Api.I.load();
  runApp(const UrdmsApp());
  // urdms://pair links (console QR code) open Device mode with the server and code filled in.
  WidgetsBinding.instance.addPostFrameCallback((_) => AgentBridge.listenForLinks((link) {
        final nav = navigatorKey.currentState;
        if (nav != null) openDeviceMode(nav, link: link);
      }));
}

Future<void> setTheme(ThemeMode m) async {
  themeMode.value = m;
  final p = await SharedPreferences.getInstance();
  await p.setString('theme', m == ThemeMode.light ? 'light' : 'dark');
}

class UrdmsApp extends StatelessWidget {
  const UrdmsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeMode,
      builder: (_, mode, _) => MaterialApp(
        title: 'URDMS Console',
        navigatorKey: navigatorKey,
        debugShowCheckedModeBanner: false,
        themeMode: mode,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeAnimationDuration: kMed,
        themeAnimationCurve: kEase,
        home: SplashGate(child: ListenableBuilder(
          listenable: Api.I,
          builder: (_, _) {
            if (Api.I.loggedIn) {
              Live.I.connect();
              return const Shell();
            }
            Live.I.disconnect();
            return const LoginPage();
          },
        )),
      ),
    );
  }
}
