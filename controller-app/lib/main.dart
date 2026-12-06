import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/api.dart';
import 'core/live.dart';
import 'ui/login_page.dart';
import 'ui/shell.dart';

final themeMode = ValueNotifier<ThemeMode>(ThemeMode.dark);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final p = await SharedPreferences.getInstance();
  themeMode.value = (p.getString('theme') ?? 'dark') == 'light' ? ThemeMode.light : ThemeMode.dark;
  await Api.I.load();
  runApp(const UrdmsApp());
}

Future<void> setTheme(ThemeMode m) async {
  themeMode.value = m;
  final p = await SharedPreferences.getInstance();
  await p.setString('theme', m == ThemeMode.light ? 'light' : 'dark');
}

class UrdmsApp extends StatelessWidget {
  const UrdmsApp({super.key});

  ThemeData _theme(Brightness b) {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF2F6FED), brightness: b);
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder(), isDense: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeMode,
      builder: (_, mode, __) => MaterialApp(
        title: 'URDMS Console',
        debugShowCheckedModeBanner: false,
        themeMode: mode,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        home: ListenableBuilder(
          listenable: Api.I,
          builder: (_, __) {
            if (Api.I.loggedIn) {
              Live.I.connect();
              return const Shell();
            }
            Live.I.disconnect();
            return const LoginPage();
          },
        ),
      ),
    );
  }
}
