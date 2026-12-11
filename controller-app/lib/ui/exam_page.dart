import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'exam_alerts.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Exam mode: pick PCs, rules and a timer; then watch a live grid of the exam PCs and a violations feed.
class ExamPage extends StatefulWidget {
  const ExamPage({super.key});

  @override
  State<ExamPage> createState() => _ExamPageState();
}

class _ExamPageState extends State<ExamPage> {
  List<Map<String, dynamic>> _sessions = [];
  List<Map<String, dynamic>> _feed = [];
  Map<String, dynamic> _defaults = {};
  bool _loaded = false;
  Timer? _poll;
  StreamSubscription? _sub;

  // form
  final _title = TextEditingController(text: 'Exam');
  final _minutes = TextEditingController(text: '60');
  final _tabs = TextEditingController(text: '1');
  final _launch = TextEditingController();
  final _sites = TextEditingController();
  final _notice = TextEditingController();
  final Set<String> _apps = {'chrome.exe'};
  final _customApps = TextEditingController();
  final Set<int> _picked = {};
  bool _blockAi = true;
  bool _fwIps = false;
  bool _starting = false;

  static const _presets = {
    'Chrome': 'chrome.exe',
    'Edge': 'msedge.exe',
    'Firefox': 'firefox.exe',
    'Notepad': 'notepad.exe',
    'Calculator': 'CalculatorApp.exe',
    'VS Code': 'Code.exe',
    'Word': 'WINWORD.EXE',
    'Excel': 'EXCEL.EXE',
    'PowerPoint': 'POWERPNT.EXE',
    'Acrobat Reader': 'AcroRd32.exe',
  };

  @override
  void initState() {
    super.initState();
    _reload();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _reload());
    _sub = Live.I.events.listen((m) {
      if (m['type'] == 'exam_violation' && mounted) {
        setState(() {
          _feed.insert(0, Map<String, dynamic>.from(m));
          if (_feed.length > 300) _feed.removeLast();
        });
      } else if (m['type'] == 'exam_changed') {
        _reload();
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Map<String, dynamic>? get _running {
    for (final s in _sessions) {
      if (s['status'] == 'ACTIVE') return s;
    }
    return null;
  }

  Future<void> _reload() async {
    try {
      final a = await Api.I.get('/api/exam/active') as List;
      final running = a.cast<Map>().where((s) => s['status'] == 'ACTIVE').toList();
      final v = await Api.I.get('/api/exam/violations${running.isEmpty ? '' : '?examId=${running.first['id']}'}') as List;
      if (_defaults.isEmpty) _defaults = Map<String, dynamic>.from(await Api.I.get('/api/exam/defaults') as Map);
      if (!mounted) return;
      setState(() {
        _sessions = [for (final s in a) Map<String, dynamic>.from(s as Map)];
        _feed = [for (final x in v) Map<String, dynamic>.from(x as Map)];
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  List<String> _lines(String s) => s.split(RegExp(r'[\n,]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  Future<void> _start() async {
    if (_picked.isEmpty) {
      toast(context, 'Choose at least one PC', error: true);
      return;
    }
    final mins = int.tryParse(_minutes.text.trim()) ?? 0;
    final ok = await confirm(
        context,
        'Start exam on ${_picked.length} PC(s)?',
        'The PCs will be locked to ${_apps.isEmpty ? 'no app' : _apps.join(', ')}. Everything else is closed, restart/shutdown and other programs are blocked, '
            '${_blockAi ? 'AI sites and apps are blocked, ' : ''}and students see a notice that the exam is monitored. '
            '${mins > 0 ? 'The exam ends automatically after $mins minutes.' : 'There is no timer: you must end the exam yourself.'}',
        ok: 'Start exam',
        danger: true);
    if (!ok || !mounted) return;
    setState(() => _starting = true);
    final launch = _launch.text.trim();
    final r = await guard(
        context,
        () => Api.I.post('/api/exam/start', {
              'title': _title.text.trim().isEmpty ? 'Exam' : _title.text.trim(),
              'deviceIds': _picked.toList(),
              'durationMinutes': mins,
              'allowedApps': [..._apps, ..._lines(_customApps.text)],
              'launch': launch.isEmpty ? [] : [launch],
              'blockedSites': _lines(_sites.text),
              'blockAi': _blockAi,
              'maxTabs': int.tryParse(_tabs.text.trim()) ?? 0,
              'notice': _notice.text.trim(),
              'firewallIps': _fwIps,
            }));
    if (mounted) setState(() => _starting = false);
    if (r != null) {
      if (mounted) toast(context, 'Exam started. PCs are being locked.');
      _reload();
    }
  }

  Future<void> _end(Map s) async {
    if (!await confirm(context, 'End "${s['title']}"?', 'All PCs are unlocked and their hosts, firewall and browser policies are restored.', ok: 'End exam', danger: true)) return;
    if (!mounted) return;
    await guard(context, () => Api.I.post('/api/exam/${s['id']}/end'), success: 'Exam ended; restoring the PCs');
    _reload();
  }

  Future<void> _release(Map s, Map d) async {
    if (!await confirm(context, 'Release ${d['name']}?', 'Unlock this PC and remove it from the exam.', ok: 'Release')) return;
    if (!mounted) return;
    await guard(context, () => Api.I.post('/api/exam/${s['id']}/devices/${d['id']}/release'));
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final run = _running;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: run != null ? _monitor(run) : _setup(),
    );
  }

  // ------------------------------------------------------------------ monitoring

  Widget _monitor(Map<String, dynamic> s) {
    final devs = (s['devices'] as List).cast<Map>();
    final endsAt = s['endsAt'] == null ? null : DateTime.tryParse('${s['endsAt']}');
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    final counts = <int, int>{};
    for (final v in _feed) {
      if (v['severity'] != 'info') counts.update(v['deviceId'] as int, (x) => x + 1, ifAbsent: () => 1);
    }
    final grid = GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 300, childAspectRatio: 1.35, crossAxisSpacing: 10, mainAxisSpacing: 10),
      itemCount: devs.length,
      itemBuilder: (_, i) {
        final d = devs[i];
        final online = d['online'] == true;
        final locked = d['locked'] == true;
        final n = counts[d['id']] ?? 0;
        return AppCard(
          padding: EdgeInsets.zero,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(
              child: Container(
                color: const Color(0xFF05070C),
                child: online
                    ? ThumbBuilder(
                        id: d['id'] as int,
                        builder: (_, img, _) => img == null ? const Center(child: CircularProgressIndicator(strokeWidth: 2)) : Image.memory(img, fit: BoxFit.cover, gaplessPlayback: true))
                    : const Center(child: Icon(Icons.power_settings_new_rounded, color: Colors.white38)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${d['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text(!online ? 'OFFLINE' : locked ? 'Locked' : 'Locking...',
                        style: TextStyle(fontSize: 11.5, color: !online ? context.pal.danger : locked ? context.pal.success : context.pal.warning)),
                  ]),
                ),
                if (n > 0) AppBadge('$n', tone: BadgeTone.danger),
                if (Api.I.isAdmin) IconButton(tooltip: 'Release this PC', icon: const Icon(Icons.lock_open_rounded, size: 18), onPressed: () => _release(s, d)),
              ]),
            ),
          ]),
        );
      },
    );
    final feed = _feedList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(children: [
          const Icon(Icons.shield_rounded, color: Colors.redAccent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${s['title']}', style: context.tt.titleLarge),
              _Countdown(endsAt: endsAt, devices: devs.length, locked: devs.where((d) => d['locked'] == true).length),
            ]),
          ),
          if (Api.I.isAdmin) AppButton('End exam', icon: Icons.stop_circle_outlined, variant: BtnVariant.destructive, compact: true, onPressed: () => _end(s)),
        ]),
      ),
      Expanded(child: wide ? Row(children: [Expanded(flex: 3, child: grid), SizedBox(width: 380, child: feed)]) : Column(children: [Expanded(flex: 3, child: grid), Expanded(flex: 2, child: feed)])),
    ]);
  }

  Widget _feedList() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text('Violations (${_feed.where((v) => v['severity'] != 'info').length})', style: context.tt.titleSmall)),
        Expanded(
          child: _feed.isEmpty
              ? const EmptyState(Icons.verified_user_outlined, 'No violations yet.')
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: _feed.length,
                  itemBuilder: (_, i) => ViolationTile(_feed[i]),
                ),
        ),
      ]);

  // ------------------------------------------------------------------ setup

  Widget _setup() {
    final devices = Live.I.sortedDevices;
    final labs = <String, List<Map<String, dynamic>>>{};
    for (final d in devices) {
      labs.putIfAbsent('${d['lab'] ?? 'No lab'}', () => []).add(d);
    }
    final last = _sessions.isEmpty ? null : _sessions.first;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Exam mode', style: context.tt.headlineSmall),
      const SizedBox(height: 4),
      Text('For supervised exams on institution-owned lab PCs. Students see a notice that the PC is monitored.', style: context.tt.bodyMedium),
      if (last != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Last exam: ${last['title']} (${last['status'].toString().toLowerCase()})', style: context.tt.bodySmall)),
      const SizedBox(height: 16),
      AppCard(
        title: '1. Choose PCs',
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (labs.isEmpty) const Text('No PCs paired yet.'),
          for (final e in labs.entries) ...[
            Row(children: [
              Text(e.key, style: context.tt.titleSmall),
              const Spacer(),
              TextButton(
                  onPressed: () => setState(() {
                        final ids = e.value.map((d) => d['id'] as int);
                        if (ids.every(_picked.contains)) {
                          _picked.removeAll(ids);
                        } else {
                          _picked.addAll(ids);
                        }
                      }),
                  child: const Text('Whole lab')),
            ]),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final d in e.value)
                FilterChip(
                  avatar: StatusDot(d['online'] == true, size: 8),
                  label: Text(deviceLabel(d)),
                  selected: _picked.contains(d['id']),
                  onSelected: (v) => setState(() => v ? _picked.add(d['id'] as int) : _picked.remove(d['id'])),
                ),
            ]),
            const SizedBox(height: 8),
          ],
        ]),
      ),
      const SizedBox(height: 12),
      AppCard(
        title: '2. Rules',
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(flex: 3, child: AppField('Exam title', controller: _title)),
            const SizedBox(width: 10),
            Expanded(child: AppField('Minutes (0 = no timer)', controller: _minutes, keyboardType: TextInputType.number)),
            const SizedBox(width: 10),
            Expanded(child: AppField('Max browser tabs', controller: _tabs, keyboardType: TextInputType.number, helper: '0 = no limit')),
          ]),
          const SizedBox(height: 14),
          Text('Allowed apps (everything else is closed)', style: context.tt.labelMedium),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in _presets.entries)
              FilterChip(label: Text(e.key), selected: _apps.contains(e.value), onSelected: (v) => setState(() => v ? _apps.add(e.value) : _apps.remove(e.value))),
          ]),
          const SizedBox(height: 10),
          AppField('Other allowed programs (exe names, comma separated)', controller: _customApps, hint: 'e.g. eclipse.exe, idea64.exe'),
          const SizedBox(height: 10),
          AppField('Start this when the exam begins (optional)', controller: _launch, hint: 'https://exam.example.edu  or  chrome.exe https://exam.example.edu', helper: 'The allowed browser opens on the exam page.'),
          const SizedBox(height: 10),
          AppField('Extra websites to block (one per line)', controller: _sites, maxLines: 3, hint: 'youtube.com\nwhatsapp.com'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _blockAi,
            onChanged: (v) => setState(() => _blockAi = v),
            title: const Text('Block AI assistants'),
            subtitle: Text('${(_defaults['aiSites'] as List?)?.length ?? 0} sites (ChatGPT, Gemini, Claude, Copilot, Perplexity, DeepSeek, Poe...) in every browser, and AI desktop apps.'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _fwIps,
            onChanged: (v) => setState(() => _fwIps = v),
            title: const Text('Also block the sites\' IP addresses in the firewall'),
            subtitle: const Text('Stronger, but can affect other sites that share the same hosting provider.'),
          ),
          AppField('Message shown to students (optional)', controller: _notice, maxLines: 2),
        ]),
      ),
      const SizedBox(height: 14),
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton('Start exam', icon: Icons.play_circle_outline_rounded, busy: _starting, onPressed: Api.I.isAdmin && !_starting ? _start : null),
      ),
      if (!Api.I.isAdmin) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Only administrators can start or end an exam.')),
      const SizedBox(height: 20),
      if (_feed.isNotEmpty) ...[
        Text('Recent exam events', style: context.tt.titleSmall),
        const SizedBox(height: 6),
        for (final v in _feed.take(15)) ViolationTile(v),
      ],
    ]);
  }
}

class _Countdown extends StatefulWidget {
  final DateTime? endsAt;
  final int devices, locked;
  const _Countdown({required this.endsAt, required this.devices, required this.locked});

  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String left = 'no timer';
    if (widget.endsAt != null) {
      final s = widget.endsAt!.difference(DateTime.now()).inSeconds.clamp(0, 1 << 30);
      left = '${s ~/ 3600}:${(s ~/ 60 % 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')} left';
    }
    return Text('$left  ·  ${widget.locked}/${widget.devices} PCs locked', style: context.tt.bodySmall);
  }
}
