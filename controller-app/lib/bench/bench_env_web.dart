import 'package:web/web.dart' as web;

/// Settings come from the page URL query (?mode=send&user=...).
Map<String, String> benchParams() => Uri.base.queryParameters;

void benchLog(String s) {
  // ignore: avoid_print
  print(s);
  final el = web.document.getElementById('bench-log') ?? (web.document.createElement('pre')..id = 'bench-log');
  if (el.parentNode == null) web.document.body!.append(el);
  el.textContent = '${el.textContent ?? ''}$s\n';
}
