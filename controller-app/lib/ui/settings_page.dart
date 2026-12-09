import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import '../main.dart';
import 'kit.dart';
import 'theme.dart';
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
    final ok = await showAppDialog<bool>(
      context,
      title: 'Change password',
      body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AppField('Current password', controller: oldP, obscure: true),
        const SizedBox(height: 12),
        AppField('New password', controller: newP, obscure: true, hint: 'At least 8 characters'),
        const SizedBox(height: 12),
        AppField('Repeat new password', controller: again, obscure: true),
      ]),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Change password', onPressed: () => Navigator.pop(c, true))),
      ],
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
    return ListView(padding: pagePadding(context), children: [
      const PageHeader('Settings', subtitle: 'Appearance, connection and account.'),
      RowGroup(children: [
        ValueListenableBuilder<ThemeMode>(
          valueListenable: themeMode,
          builder: (_, m, _) => AppRow(
            leading: const IconTile(Icons.dark_mode_outlined),
            title: 'Dark mode',
            subtitle: 'Easier on the eyes in a dim lab.',
            trailing: Switch(value: m == ThemeMode.dark, onChanged: (v) => setTheme(v ? ThemeMode.dark : ThemeMode.light)),
            onTap: () => setTheme(m == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark),
          ),
        ),
        AppRow(
          leading: const IconTile(Icons.dns_outlined),
          title: 'Core server',
          subtitle: '${Api.I.baseUrl}  (${Live.I.status})',
        ),
        AppRow(
          leading: const IconTile(Icons.person_outline),
          title: '${Api.I.username}',
          subtitle: 'Role: ${Api.I.role}',
          trailing: AppButton('Change password', variant: BtnVariant.outline, compact: true, onPressed: _changePassword),
        ),
      ]),
      const SizedBox(height: 12),
      AppCard(
        title: 'JARVIS AI service',
        description: 'Address of the ai-service (FastAPI + Gemini). Default: same host as the server, port 8090.',
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(child: AppField('AI service URL', controller: _ai, mono: true)),
          const SizedBox(width: 8),
          AppButton('Save', onPressed: () async {
            await Api.I.saveUrls(Api.I.baseUrl, _ai.text);
            if (context.mounted) toast(context, 'Saved');
          }),
        ]),
      ),
      const SizedBox(height: 12),
      AppCard(
        muted: true,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const BrandMark(size: 36),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('URDMS Console 1.0.0', style: context.tt.titleSmall),
              const SizedBox(height: 2),
              Text('Remote monitoring, control and software management for Windows and Android devices. Remote sessions are always visible on the managed device.',
                  style: context.tt.bodySmall),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 20),
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton('Sign out', icon: Icons.logout_rounded, variant: BtnVariant.outline, onPressed: () => Api.I.logout()),
      ),
    ]);
  }
}
