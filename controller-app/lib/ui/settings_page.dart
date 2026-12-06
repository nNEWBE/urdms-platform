import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import '../main.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _ai = TextEditingController(text: Api.I.aiUrl);

  Future<void> _changePassword() async {
    final oldP = TextEditingController(), newP = TextEditingController(), again = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Change password'),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: oldP, obscureText: true, decoration: const InputDecoration(labelText: 'Current password')),
            const SizedBox(height: 10),
            TextField(controller: newP, obscureText: true, decoration: const InputDecoration(labelText: 'New password (min 8)')),
            const SizedBox(height: 10),
            TextField(controller: again, obscureText: true, decoration: const InputDecoration(labelText: 'Repeat new password')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Change')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (newP.text != again.text) {
      toast(context, 'Passwords do not match', error: true);
      return;
    }
    await guard(context, () => Api.I.post('/api/me/password', {'oldPassword': oldP.text, 'newPassword': newP.text}),
        success: 'Password changed');
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Settings', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 12),
      Card(
        child: Column(children: [
          ValueListenableBuilder<ThemeMode>(
            valueListenable: themeMode,
            builder: (_, m, __) => SwitchListTile(
              secondary: const Icon(Icons.dark_mode),
              title: const Text('Dark mode'),
              value: m == ThemeMode.dark,
              onChanged: (v) => setTheme(v ? ThemeMode.dark : ThemeMode.light),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.dns),
            title: const Text('Core server'),
            subtitle: Text('${Api.I.baseUrl}  ·  ${Live.I.status}'),
          ),
          ListTile(
            leading: const Icon(Icons.person),
            title: Text('${Api.I.username}'),
            subtitle: Text('Role: ${Api.I.role}'),
            trailing: OutlinedButton(onPressed: _changePassword, child: const Text('Change password')),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('JARVIS AI service', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text('Address of the ai-service (FastAPI + Gemini). Default: same host as the server, port 8090.'),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: TextField(controller: _ai, decoration: const InputDecoration(labelText: 'AI service URL'))),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () async {
                  await Api.I.saveUrls(Api.I.baseUrl, _ai.text);
                  if (context.mounted) toast(context, 'Saved');
                },
                child: const Text('Save'),
              ),
            ]),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Card(
        child: ListTile(
          leading: const Icon(Icons.info_outline),
          title: const Text('URDMS Console 1.0.0'),
          subtitle: const Text('Unified Remote Device Management System — LAN-first remote monitoring, control and '
              'software management for Windows and Android devices. Remote sessions are always visible on the managed device.'),
          isThreeLine: true,
        ),
      ),
      const SizedBox(height: 12),
      Center(
        child: OutlinedButton.icon(onPressed: () => Api.I.logout(), icon: const Icon(Icons.logout), label: const Text('Sign out')),
      ),
    ]);
  }
}
