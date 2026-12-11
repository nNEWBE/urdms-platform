import 'dart:io';

/// Settings come from environment variables named BENCH_*.
Map<String, String> benchParams() => {
      for (final e in Platform.environment.entries)
        if (e.key.startsWith('BENCH_')) e.key.substring(6).toLowerCase(): e.value,
    };

void benchLog(String s) {
  // ignore: avoid_print
  print(s);
  final f = Platform.environment['BENCH_LOG'];
  if (f != null) File(f).writeAsStringSync('$s\n', mode: FileMode.append);
}
