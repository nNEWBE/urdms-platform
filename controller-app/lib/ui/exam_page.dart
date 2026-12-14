import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'exam_alerts.dart';
import 'kit.dart';
import 'software_tab.dart';
import 'theme.dart';
import 'widgets.dart';

/// Exam mode: choose PCs, scan allowed PC apps cleanly, configure websites/rules or load saved profiles,
/// and watch live PC screens alongside a real-time violations feed.
class ExamPage extends StatefulWidget {
  const ExamPage({super.key});

  @override
  State<ExamPage> createState() => _ExamPageState();
}

class _ExamPageState extends State<ExamPage> {
  static const _profilesKey = 'urdms_exam_profiles_v1';

  List<Map<String, dynamic>> _sessions = [];

  /// Live exam events live in a notifier so only the activity panel rebuilds on new events.
  final ValueNotifier<List<Map<String, dynamic>>> _feedN = ValueNotifier([]);
  List<Map<String, dynamic>> get _feed => _feedN.value;
  bool _scanOpen = false;
  bool _moreOpen = false;
  bool _sitesOpen = false;
  Map<String, dynamic> _defaults = {};
  bool _loaded = false;
  Timer? _poll;
  StreamSubscription? _sub;

  // Exam rule controllers & state
  final _title = TextEditingController(text: 'Exam');
  final _minutes = TextEditingController(text: '60');
  final _tabs = TextEditingController(text: '1');
  final _launch = TextEditingController();
  final _notice = TextEditingController();
  final _customExe = TextEditingController();
  final _siteInput = TextEditingController();
  final _scanQuery = TextEditingController();

  /// Map of canonical lowercased exe -> {exe, label} so UI chips show friendly names cleanly.
  final Map<String, ({String exe, String label})> _allowed = {};
  final List<String> _blockedSites = [];
  final Set<int> _picked = {};
  bool _blockAi = true;
  bool _fwIps = false;
  bool _starting = false;

  // PC app scanner & running process state
  int? _scanDeviceId;
  String? _scannedDeviceName;
  bool _scanning = false;
  List<Map<String, dynamic>>? _scannedApps;
  List<String> _runningExes = [];
  Map<String, String> _tags = {};
  String _scanCat = 'All';

  static const _presets = <({String label, String exe})>[
    (label: 'Chrome', exe: 'chrome.exe'),
    (label: 'Edge', exe: 'msedge.exe'),
    (label: 'Firefox', exe: 'firefox.exe'),
    (label: 'VS Code', exe: 'Code.exe'),
    (label: 'Antigravity IDE', exe: 'Antigravity IDE.exe'),
    (label: 'Notepad', exe: 'notepad.exe'),
    (label: 'Calculator', exe: 'CalculatorApp.exe'),
    (label: 'Word', exe: 'WINWORD.EXE'),
    (label: 'Excel', exe: 'EXCEL.EXE'),
    (label: 'PowerPoint', exe: 'POWERPNT.EXE'),
    (label: 'Acrobat Reader', exe: 'AcroRd32.exe'),
  ];

  static const _commonBlocked = [
    'youtube.com',
    'whatsapp.com',
    'facebook.com',
    'discord.com',
    'reddit.com',
  ];

  static const _fallbackExeHints = <String, String>{
    'google chrome': 'chrome.exe',
    'microsoft edge': 'msedge.exe',
    'mozilla firefox': 'firefox.exe',
    'brave': 'brave.exe',
    'visual studio code': 'Code.exe',
    'antigravity ide': 'Antigravity IDE.exe',
    'antigravity': 'Antigravity.exe',
    'notepad++': 'notepad++.exe',
    'intellij idea': 'idea64.exe',
    'pycharm': 'pycharm64.exe',
    'clion': 'clion64.exe',
    'android studio': 'studio64.exe',
    'eclipse': 'eclipse.exe',
    'code::blocks': 'codeblocks.exe',
    'dev-c++': 'devcpp.exe',
    'sublime text': 'sublime_text.exe',
    'python': 'python.exe',
    'microsoft word': 'WINWORD.EXE',
    'microsoft excel': 'EXCEL.EXE',
    'microsoft powerpoint': 'POWERPNT.EXE',
    'adobe acrobat': 'AcroRd32.exe',
    'vlc': 'vlc.exe',
    'windows calculator': 'CalculatorApp.exe',
  };

  static const _ignoredProcExes = <String>{
    'svchost.exe',
    'dwm.exe',
    'csrss.exe',
    'winlogon.exe',
    'wininit.exe',
    'services.exe',
    'lsass.exe',
    'smss.exe',
    'sihost.exe',
    'ctfmon.exe',
    'taskhostw.exe',
    'explorer.exe',
    'runtimebroker.exe',
    'searchhost.exe',
    'searchapp.exe',
    'startmenuexperiencehost.exe',
    'shellexperiencehost.exe',
    'textinputhost.exe',
    'applicationframehost.exe',
    'fontdrvhost.exe',
    'conhost.exe',
    'dllhost.exe',
    'spoolsv.exe',
    'audiodg.exe',
    'dashost.exe',
    'wudfhost.exe',
    'registry',
    'system',
    'memory compression',
    'idle',
    'system idle process',
    'javaw.exe',
    'java.exe',
    'urdms_controller.exe',
  };

  @override
  void initState() {
    super.initState();
    _loadProfiles();
    _reload();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _reload());
    _sub = Live.I.events.listen((m) {
      if (m['type'] == 'exam_violation' && mounted) {
        final next = [Map<String, dynamic>.from(m), ..._feed];
        if (next.length > 300) next.removeRange(300, next.length);
        _feedN.value = next;
      } else if (m['type'] == 'exam_changed') {
        _reload();
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _sub?.cancel();
    _feedN.dispose();
    _title.dispose();
    _minutes.dispose();
    _tabs.dispose();
    _launch.dispose();
    _notice.dispose();
    _customExe.dispose();
    _siteInput.dispose();
    _scanQuery.dispose();
    super.dispose();
  }

  Map<String, dynamic>? get _running {
    for (final s in _sessions) {
      if (s['status'] == 'ACTIVE') return s;
    }
    return null;
  }

  // Saved reusable exam profiles
  List<Map<String, dynamic>> _profiles = [];

  String _sessSig = '', _feedSig = '';

  Future<void> _reload() async {
    try {
      final a = await Api.I.get('/api/exam/active') as List;
      final running = a
          .cast<Map>()
          .where((s) => s['status'] == 'ACTIVE')
          .toList();
      final v = await Api.I.get(
        '/api/exam/violations${running.isEmpty ? '' : '?examId=${running.first['id']}'}',
      ) as List;
      if (_defaults.isEmpty)
        _defaults = Map<String, dynamic>.from(
          await Api.I.get('/api/exam/defaults') as Map,
        );
      if (!mounted) return;
      // The poll runs every 3s: only touch the UI when something actually changed.
      final sessions = [for (final s in a) Map<String, dynamic>.from(s as Map)];
      final feed = [for (final x in v) Map<String, dynamic>.from(x as Map)];
      final sig = jsonEncode(sessions);
      final feedSig = jsonEncode(feed);
      if (feedSig != _feedSig) {
        _feedSig = feedSig;
        _feedN.value = feed;
      }
      if (!_loaded || sig != _sessSig) {
        _sessSig = sig;
        setState(() {
          _sessions = sessions;
          _loaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _loadProfiles() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_profilesKey);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw) as List;
      if (!mounted) return;
      setState(
        () => _profiles = [
          for (final x in list) Map<String, dynamic>.from(x as Map),
        ],
      );
    } catch (_) {}
  }

  Future<void> _saveProfiles() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_profilesKey, jsonEncode(_profiles));
  }

  Future<void> _saveCurrentProfile() async {
    final name = await prompt(
      context,
      'Save exam profile',
      label: 'Profile name',
      initial: _title.text.trim(),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final n = name.trim();
    final entry = <String, dynamic>{
      'profileName': n,
      'title': _title.text.trim().isEmpty ? 'Exam' : _title.text.trim(),
      'minutes': _minutes.text.trim(),
      'tabs': _tabs.text.trim(),
      'launch': _launch.text.trim(),
      'notice': _notice.text.trim(),
      'blockAi': _blockAi,
      'fwIps': _fwIps,
      'sites': List<String>.from(_blockedSites),
      'apps': [
        for (final a in _allowed.values) {'exe': a.exe, 'label': a.label},
      ],
    };
    setState(() {
      _profiles.removeWhere(
        (p) => '${p['profileName']}'.toLowerCase() == n.toLowerCase(),
      );
      _profiles.insert(0, entry);
    });
    await _saveProfiles();
    if (mounted) toast(context, 'Saved profile "$n"');
  }

  void _applyProfile(Map<String, dynamic> p) {
    setState(() {
      _title.text = '${p['title'] ?? 'Exam'}';
      _minutes.text = '${p['minutes'] ?? '60'}';
      _tabs.text = '${p['tabs'] ?? '1'}';
      _launch.text = '${p['launch'] ?? ''}';
      _notice.text = '${p['notice'] ?? ''}';
      _blockAi = p['blockAi'] != false;
      _fwIps = p['fwIps'] == true;
      _blockedSites
        ..clear()
        ..addAll([for (final s in (p['sites'] as List? ?? const [])) '$s']);
      _allowed.clear();
      for (final a in (p['apps'] as List? ?? const [])) {
        final m = a as Map;
        final exe = '${m['exe'] ?? ''}'.trim();
        final label = '${m['label'] ?? exe}'.trim();
        if (exe.isNotEmpty) _allowed[_normKey(exe)] = (exe: exe, label: label);
      }
    });
    toast(context, 'Loaded profile "${p['profileName']}"');
  }

  static String _normKey(String exe) {
    var s = exe.trim().toLowerCase();
    final sl = s.lastIndexOf(RegExp(r'[\\/]'));
    if (sl >= 0) s = s.substring(sl + 1);
    return s.isEmpty || s.endsWith('.exe') ? s : '$s.exe';
  }

  static String _cleanExe(String exe) {
    var s = exe.trim();
    final sl = s.lastIndexOf(RegExp(r'[\\/]'));
    if (sl >= 0) s = s.substring(sl + 1);
    if (s.isEmpty) return '';
    return s.toLowerCase().endsWith('.exe') ? s : '$s.exe';
  }

  void _allowExe(String exe, String label) {
    final cleaned = _cleanExe(exe);
    if (cleaned.isEmpty) return;
    setState(
      () => _allowed[_normKey(cleaned)] = (
        exe: cleaned,
        label: label.trim().isEmpty ? cleaned : label.trim(),
      ),
    );
  }

  void _removeExe(String exeOrKey) =>
      setState(() => _allowed.remove(_normKey(exeOrKey)));

  String? _detectedExeForApp(Map<String, dynamic> app) {
    final direct = '${app['exeName'] ?? ''}'.trim();
    if (direct.isNotEmpty) return direct;
    final nameLow = '${app['name'] ?? ''}'.toLowerCase();
    for (final e in _fallbackExeHints.entries) {
      if (nameLow.contains(e.key)) return e.value;
    }
    return null;
  }

  Future<void> _scanPcApps([int? preferredId]) async {
    final onlinePcs = Live.I.sortedDevices
        .where((d) => d['online'] == true)
        .toList();
    if (onlinePcs.isEmpty) {
      toast(context, 'No online PCs available to scan.', error: true);
      return;
    }
    int? targetId = preferredId ?? _scanDeviceId;
    if (targetId == null || !onlinePcs.any((d) => d['id'] == targetId)) {
      final pickedOnline = onlinePcs
          .where((d) => _picked.contains(d['id']))
          .toList();
      targetId =
          (pickedOnline.isNotEmpty ? pickedOnline.first : onlinePcs.first)['id']
              as int;
    }
    final targetDev = onlinePcs.firstWhere((d) => d['id'] == targetId);

    setState(() {
      _scanDeviceId = targetId;
      _scanning = true;
    });
    try {
      try {
        final t = await Api.I.get('/api/software/tags');
        _tags = {
          for (final e in (t['tags'] as Map).entries) '${e.key}': '${e.value}',
        };
      } catch (_) {}
      if (!mounted) return;
      final idToScan = targetId;
      Future<Map<String, dynamic>?> fetchProcs() async {
        try {
          return await Api.I.command(idToScan, 'list_processes', {
            'limit': 80,
          }, 20);
        } catch (_) {
          return null;
        }
      }

      final results = await Future.wait<dynamic>([
        guard(context, () => Api.I.command(idToScan, 'list_apps', {}, 60)),
        fetchProcs(),
      ]);
      if (!mounted) return;
      final r = results[0];
      final pr = results[1];
      final seenRunning = <String>{};
      final running = <String>[];
      if (pr != null && pr['status'] == 'OK') {
        try {
          for (final p in (jsonDecode('${pr['output']}') as List)) {
            final rawName = '${p['name'] ?? ''}'.trim();
            if (rawName.isEmpty) continue;
            final exe = rawName.toLowerCase().endsWith('.exe')
                ? rawName
                : '$rawName.exe';
            final low = exe.toLowerCase();
            if (_ignoredProcExes.contains(low) || seenRunning.contains(low))
              continue;
            seenRunning.add(low);
            running.add(exe);
          }
        } catch (_) {}
      }
      if (r != null && r['status'] == 'OK') {
        final rawList = jsonDecode(r['output']) as List;
        final apps = [
          for (final a in rawList) Map<String, dynamic>.from(a as Map),
        ];
        apps.sort((a, b) {
          final ea = _detectedExeForApp(a) != null ? 0 : 1;
          final eb = _detectedExeForApp(b) != null ? 0 : 1;
          if (ea != eb) return ea - eb;
          return '${a['name']}'.toLowerCase().compareTo(
            '${b['name']}'.toLowerCase(),
          );
        });
        setState(() {
          _scannedApps = apps;
          _runningExes = running;
          _scannedDeviceName = deviceLabel(targetDev);
          _scanning = false;
        });
        toast(
          context,
          'Scanned ${apps.length} apps from ${deviceLabel(targetDev)}',
        );
      } else {
        setState(() {
          _runningExes = running;
          _scanning = false;
        });
        if (r != null)
          toast(context, 'Scan failed: ${r['output']}', error: true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _scanning = false);
        toast(context, 'Scan failed: $e', error: true);
      }
    }
  }

  Future<void> _toggleScannedApp(Map<String, dynamic> app) async {
    final name = '${app['name'] ?? ''}'.trim();
    final detected = _detectedExeForApp(app);
    if (detected != null) {
      final key = _normKey(detected);
      if (_allowed.containsKey(key)) {
        _removeExe(key);
      } else {
        _allowExe(detected, name);
      }
      return;
    }
    final guess =
        '${name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '')}.exe';
    final entered = await prompt(
      context,
      'Executable for $name',
      label: 'Program .exe filename',
      initial: guess == '.exe' ? '' : guess,
    );
    if (entered == null || entered.trim().isEmpty || !mounted) return;
    _allowExe(entered.trim(), name);
  }

  void _addCustomExes() {
    final parts = _customExe.text
        .split(RegExp(r'[\n,;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty);
    var added = 0;
    for (final p in parts) {
      _allowExe(p, p);
      added++;
    }
    if (added > 0) _customExe.clear();
  }

  void _addBlockedSite([String? direct]) {
    final raw = (direct ?? _siteInput.text)
        .split(RegExp(r'[\s,;]+'))
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty);
    setState(() {
      for (var d in raw) {
        d = d.replaceFirst(RegExp(r'^https?://'), '').split('/').first;
        if (d.isNotEmpty && !_blockedSites.contains(d)) _blockedSites.add(d);
      }
      if (direct == null) _siteInput.clear();
    });
  }

  Future<void> _start() async {
    if (_picked.isEmpty) {
      toast(context, 'Choose at least one PC first.', error: true);
      return;
    }
    // Include any uncommitted text typed inside custom exe / site / launch fields smoothly
    if (_customExe.text.trim().isNotEmpty) _addCustomExes();
    if (_siteInput.text.trim().isNotEmpty) _addBlockedSite();
    final launch = _launch.text.trim();
    if (launch.isNotEmpty) {
      final first = launch.startsWith('"')
          ? launch.substring(
              1,
              launch.indexOf('"', 1) > 0
                  ? launch.indexOf('"', 1)
                  : launch.length,
            )
          : launch.split(RegExp(r'\s+')).first;
      final low = first.toLowerCase();
      if (first.isNotEmpty &&
          !low.startsWith('http://') &&
          !low.startsWith('https://')) {
        _allowExe(first, first);
      }
    }

    final mins = int.tryParse(_minutes.text.trim()) ?? 0;
    final exeList = [for (final a in _allowed.values) a.exe];
    final ok = await confirm(
      context,
      'Start exam on ${_picked.length} PC(s)?',
      '${exeList.isEmpty ? 'WARNING: No allowed apps selected! ALL open user programs will be closed.' : 'Only these allowed apps will stay open: ${exeList.join(', ')}.'} '
          'Every other app is closed, restart/shutdown and blocked shortcuts are disabled, '
          '${_blockAi ? 'AI sites and AI apps are blocked, ' : ''}and students see a monitored exam notice. '
          '${mins > 0 ? 'The exam ends automatically after $mins minutes.' : 'No timer: you must end the exam manually.'}',
      ok: 'Start exam',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() => _starting = true);
    final r = await guard(
      context,
      () => Api.I.post('/api/exam/start', {
        'title': _title.text.trim().isEmpty ? 'Exam' : _title.text.trim(),
        'deviceIds': _picked.toList(),
        'durationMinutes': mins,
        'allowedApps': exeList,
        'launch': launch.isEmpty ? [] : [launch],
        'blockedSites': _blockedSites,
        'blockAi': _blockAi,
        'maxTabs': int.tryParse(_tabs.text.trim()) ?? 0,
        'notice': _notice.text.trim(),
        'firewallIps': _fwIps,
      }),
    );
    if (mounted) setState(() => _starting = false);
    if (r != null) {
      if (mounted) toast(context, 'Exam started. PCs are being locked.');
      _reload();
    }
  }

  Future<void> _end(Map s) async {
    if (!await confirm(
      context,
      'End "${s['title']}"?',
      'All PCs are unlocked and their hosts, firewall and browser policies are restored.',
      ok: 'End exam',
      danger: true,
    ))
      return;
    if (!mounted) return;
    await guard(
      context,
      () => Api.I.post('/api/exam/${s['id']}/end'),
      success: 'Exam ended; restoring the PCs',
    );
    _reload();
  }

  Future<void> _release(Map s, Map d) async {
    if (!await confirm(
      context,
      'Release ${d['name']}?',
      'Unlock this PC and remove it from the exam.',
      ok: 'Release',
    ))
      return;
    if (!mounted) return;
    await guard(
      context,
      () => Api.I.post('/api/exam/${s['id']}/devices/${d['id']}/release'),
    );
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
    final endsAt = s['endsAt'] == null
        ? null
        : DateTime.tryParse('${s['endsAt']}');
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    final grid = GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 300,
        childAspectRatio: 1.35,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: devs.length,
      itemBuilder: (_, i) {
        final d = devs[i];
        final online = d['online'] == true;
        final locked = d['locked'] == true;
        return RepaintBoundary(
          child: AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Container(
                    color: const Color(0xFF05070C),
                    child: online
                        ? ThumbBuilder(
                            id: d['id'] as int,
                            builder: (_, img, _) => img == null
                                ? const Center(
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Image.memory(
                                    img,
                                    fit: BoxFit.cover,
                                    gaplessPlayback: true,
                                    cacheWidth: 640,
                                    filterQuality: FilterQuality.low,
                                  ),
                          )
                        : const Center(
                            child: Icon(
                              Icons.power_settings_new_rounded,
                              color: Colors.white38,
                            ),
                          ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${d['name']}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              !online
                                  ? 'OFFLINE'
                                  : locked
                                  ? 'Locked'
                                  : 'Locking...',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: !online
                                    ? context.pal.danger
                                    : locked
                                    ? context.pal.success
                                    : context.pal.warning,
                              ),
                            ),
                          ],
                        ),
                      ),
                      ValueListenableBuilder<List<Map<String, dynamic>>>(
                        valueListenable: _feedN,
                        builder: (_, feed, _) {
                          final n = feed
                              .where(
                                (v) =>
                                    v['severity'] != 'info' &&
                                    v['deviceId'] == d['id'],
                              )
                              .length;
                          return n > 0
                              ? AppBadge('$n', tone: BadgeTone.danger)
                              : const SizedBox.shrink();
                        },
                      ),
                      if (Api.I.isAdmin)
                        IconButton(
                          tooltip: 'Release this PC',
                          icon: const Icon(Icons.lock_open_rounded, size: 18),
                          onPressed: () => _release(s, d),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    final feed = Padding(
      padding: const EdgeInsets.fromLTRB(0, 12, 12, 12),
      child: LiveActivityPanel(feed: _feedN),
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: [
              const Icon(Icons.shield_rounded, color: Colors.redAccent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${s['title']}', style: context.tt.titleLarge),
                    _Countdown(
                      endsAt: endsAt,
                      devices: devs.length,
                      locked: devs.where((d) => d['locked'] == true).length,
                    ),
                  ],
                ),
              ),
              if (Api.I.isAdmin)
                AppButton(
                  'End exam',
                  icon: Icons.stop_circle_outlined,
                  variant: BtnVariant.destructive,
                  compact: true,
                  onPressed: () => _end(s),
                ),
            ],
          ),
        ),
        Expanded(
          child: wide
              ? Row(
                  children: [
                    Expanded(child: grid),
                    SizedBox(width: 400, child: feed),
                  ],
                )
              : Column(
                  children: [
                    Expanded(flex: 3, child: grid),
                    Expanded(
                      flex: 2,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 0, 0),
                        child: feed,
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ setup UI

  Widget _setup() {
    final last = _sessions.isEmpty ? null : _sessions.first;
    final wide = MediaQuery.sizeOf(context).width >= 960;

    return ListView(
      padding: pagePadding(context),
      children: [
        PageHeader(
          'Exam mode',
          subtitle:
              'Lock lab PCs down to approved apps during exams, block AI tools, and monitor violations live.'
              '${last != null ? '  Last: ${last['title']} (${last['status'].toString().toLowerCase()}).' : ''}',
          actions: [
            AppButton(
              'Save profile',
              icon: Icons.bookmark_add_outlined,
              variant: BtnVariant.outline,
              compact: true,
              onPressed: _saveCurrentProfile,
            ),
          ],
        ),
        if (_profiles.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Saved profiles:',
                style: context.tt.labelMedium?.copyWith(
                  color: context.cs.onSurfaceVariant,
                ),
              ),
              for (final p in _profiles)
                InputChip(
                  avatar: const Icon(Icons.bolt_rounded, size: 16),
                  label: Text('${p['profileName']}'),
                  onPressed: () => _applyProfile(p),
                  onDeleted: () async {
                    setState(() => _profiles.remove(p));
                    await _saveProfiles();
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],

        // 1. Target PCs
        RepaintBoundary(
          child: ListenableBuilder(
            listenable: Live.I,
            builder: (context, _) {
              final devices = Live.I.sortedDevices;
              final onlinePcs = devices
                  .where((d) => d['online'] == true)
                  .toList();
              final labs = <String, List<Map<String, dynamic>>>{};
              for (final d in devices) {
                labs.putIfAbsent('${d['lab'] ?? 'No lab'}', () => []).add(d);
              }
              final sel = devices
                  .where(
                    (d) => _picked.contains(d['id']) && d['online'] == true,
                  )
                  .length;
              return _buildPcsCard(context, devices, onlinePcs, labs, sel);
            },
          ),
        ),
        const SizedBox(height: 12),

        // 2. Exam details & Restrictions (responsive 2-col on desktop)
        RepaintBoundary(
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 6, child: _buildBasicsCard(context)),
                    const SizedBox(width: 12),
                    Expanded(flex: 5, child: _buildSitesCard(context)),
                  ],
                )
              : Column(
                  children: [
                    _buildBasicsCard(context),
                    const SizedBox(height: 12),
                    _buildSitesCard(context),
                  ],
                ),
        ),
        const SizedBox(height: 12),

        // 3. Allowed Apps + Live PC App Scanner
        RepaintBoundary(
          child: ListenableBuilder(
            listenable: Live.I,
            builder: (context, _) => _buildAllowedAppsCard(
              context,
              Live.I.sortedDevices.where((d) => d['online'] == true).toList(),
            ),
          ),
        ),
        const SizedBox(height: 14),

        // Launch bar
        ListenableBuilder(
          listenable: Live.I,
          builder: (context, _) => _buildStartBar(
            context,
            Live.I.sortedDevices
                .where((d) => _picked.contains(d['id']) && d['online'] == true)
                .length,
          ),
        ),

        const SizedBox(height: 16),
        ValueListenableBuilder<List<Map<String, dynamic>>>(
          valueListenable: _feedN,
          builder: (context, feed, _) => feed.isEmpty
              ? const SizedBox.shrink()
              : SizedBox(
                  height: 300,
                  child: LiveActivityPanel(feed: _feedN, cap: 50),
                ),
        ),
      ],
    );
  }

  Widget _buildPcsCard(
    BuildContext context,
    List<Map<String, dynamic>> devices,
    List<Map<String, dynamic>> onlinePcs,
    Map<String, List<Map<String, dynamic>>> labs,
    int selectedOnlineCount,
  ) {
    return AppCard(
      title: '1. Choose PCs',
      description: _picked.isEmpty
          ? '${onlinePcs.length} of ${devices.length} PCs online now.'
          : '${_picked.length} selected ($selectedOnlineCount online). Offline PCs lock automatically as soon as they reconnect.',
      trailing: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          AppButton(
            'All online (${onlinePcs.length})',
            variant: BtnVariant.secondary,
            compact: true,
            onPressed: onlinePcs.isEmpty
                ? null
                : () => setState(
                    () => _picked.addAll(onlinePcs.map((d) => d['id'] as int)),
                  ),
          ),
          if (_picked.isNotEmpty)
            AppButton(
              'Clear',
              variant: BtnVariant.ghost,
              compact: true,
              onPressed: () => setState(() => _picked.clear()),
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (labs.isEmpty) const Text('No PCs paired yet.'),
          for (final e in labs.entries) ...[
            Row(
              children: [
                Text(e.key, style: context.tt.titleSmall),
                const SizedBox(width: 8),
                Text(
                  '${e.value.where((d) => d['online'] == true).length}/${e.value.length} online',
                  style: context.tt.bodySmall?.copyWith(
                    color: context.cs.onSurfaceVariant,
                  ),
                ),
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
                  child: Text(
                    e.value.every((d) => _picked.contains(d['id']))
                        ? 'Deselect lab'
                        : 'Select lab',
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final d in e.value)
                  FilterChip(
                    avatar: StatusDot(d['online'] == true, size: 8),
                    label: Text(deviceLabel(d)),
                    selected: _picked.contains(d['id']),
                    onSelected: (v) => setState(
                      () => v
                          ? _picked.add(d['id'] as int)
                          : _picked.remove(d['id']),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildBasicsCard(BuildContext context) {
    return AppCard(
      title: '2. Exam details & timer',
      description: 'Title, duration and browser tab cap.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppField('Exam title', controller: _title),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppField(
                      'Duration (minutes)',
                      controller: _minutes,
                      keyboardType: TextInputType.number,
                      helper: '0 = no auto-stop',
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final m in [30, 60, 90, 120, 0])
                          ChoiceChip(
                            label: Text(m == 0 ? 'No timer' : '${m}m'),
                            selected: _minutes.text.trim() == '$m',
                            onSelected: (_) =>
                                setState(() => _minutes.text = '$m'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppField(
                      'Max browser tabs',
                      controller: _tabs,
                      keyboardType: TextInputType.number,
                      helper: '0 = unlimited',
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in [1, 3, 0])
                          ChoiceChip(
                            label: Text(
                              t == 0
                                  ? 'Unlimited'
                                  : '$t tab${t == 1 ? '' : 's'}',
                            ),
                            selected: _tabs.text.trim() == '$t',
                            onSelected: (_) =>
                                setState(() => _tabs.text = '$t'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _Disclosure(
            title: 'More options',
            summary: 'start page, student notice',
            open: _moreOpen,
            onToggle: () => setState(() => _moreOpen = !_moreOpen),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppField(
                  'Open when exam starts (optional)',
                  controller: _launch,
                  hint: 'https://exam.example.edu  or  chrome.exe https://exam.example.edu',
                ),
                const SizedBox(height: 10),
                AppField(
                  'Notice banner for students (optional)',
                  controller: _notice,
                  maxLines: 2,
                  hint: 'e.g. Exam in progress — stay on the exam window.',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSitesCard(BuildContext context) {
    return AppCard(
      title: '3. AI & website blocks',
      description: 'AI assistants and distracting domains.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _blockAi,
            onChanged: (v) => setState(() => _blockAi = v),
            title: const Text('Block AI assistants'),
            subtitle: Text(
              '${(_defaults['aiSites'] as List?)?.length ?? 0} AI sites and AI desktop apps.',
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _fwIps,
            onChanged: (v) => setState(() => _fwIps = v),
            title: const Text('Also block site IPs in Windows Firewall'),
            subtitle: const Text(
              'Stronger, but may affect sites sharing a CDN IP.',
            ),
          ),
          const SizedBox(height: 4),
          _Disclosure(
            title: 'Extra websites',
            summary: _blockedSites.isEmpty
                ? 'none added'
                : '${_blockedSites.length} blocked',
            open: _sitesOpen,
            onToggle: () => setState(() => _sitesOpen = !_sitesOpen),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: AppField(
                        'Extra websites to block',
                        controller: _siteInput,
                        hint: 'youtube.com (press Enter or Add)',
                        onSubmitted: (_) => _addBlockedSite(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    AppButton(
                      'Add',
                      icon: Icons.add_rounded,
                      variant: BtnVariant.secondary,
                      onPressed: _addBlockedSite,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final s in _commonBlocked)
                      if (!_blockedSites.contains(s))
                        ActionChip(
                          avatar: const Icon(Icons.add_rounded, size: 15),
                          label: Text(s, style: const TextStyle(fontSize: 12)),
                          onPressed: () => _addBlockedSite(s),
                        ),
                  ],
                ),
                if (_blockedSites.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final s in _blockedSites)
                        InputChip(
                          avatar: const Icon(Icons.block_rounded, size: 15),
                          label: Text(s),
                          onDeleted: () =>
                              setState(() => _blockedSites.remove(s)),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllowedAppsCard(
    BuildContext context,
    List<Map<String, dynamic>> onlinePcs,
  ) {
    final scanTarget =
        _scanDeviceId != null && onlinePcs.any((d) => d['id'] == _scanDeviceId)
        ? _scanDeviceId
        : (onlinePcs.where((d) => _picked.contains(d['id'])).firstOrNull ??
                  onlinePcs.firstOrNull)?['id']
              as int?;

    final allScanned = _scannedApps ?? const <Map<String, dynamic>>[];
    final counts = <String, int>{};
    for (final a in allScanned) {
      counts.update(categoryOf(a, _tags), (v) => v + 1, ifAbsent: () => 1);
    }
    final q = _scanQuery.text.trim().toLowerCase();
    final filtered = allScanned.where((a) {
      if (_scanCat != 'All' && categoryOf(a, _tags) != _scanCat) return false;
      if (q.isEmpty) return true;
      final hay = '${a['name']} ${a['publisher'] ?? ''} ${a['exeName'] ?? ''}'
          .toLowerCase();
      return hay.contains(q);
    }).toList();

    return AppCard(
      title: '4. Allowed apps (everything else is closed)',
      description: 'Only these programs stay open during the exam.',
      trailing: AppBadge(
        '${_allowed.length} allowed',
        tone: _allowed.isEmpty ? BadgeTone.warning : BadgeTone.accent,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_allowed.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'No apps allowed yet — full kiosk lockdown (all non-Windows user apps will be closed).',
                style: TextStyle(color: context.pal.warning, fontSize: 12.5),
              ),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in _allowed.values)
                  InputChip(
                    avatar: const Icon(
                      Icons.check_circle_outline_rounded,
                      size: 16,
                    ),
                    label: Text(
                      e.label.toLowerCase() == e.exe.toLowerCase()
                          ? e.exe
                          : '${e.label} (${e.exe})',
                    ),
                    onDeleted: () => _removeExe(e.exe),
                  ),
              ],
            ),
          const SizedBox(height: 12),
          Text(
            'Quick presets',
            style: context.tt.labelMedium?.copyWith(
              color: context.cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final p in _presets)
                FilterChip(
                  label: Text(p.label),
                  selected: _allowed.containsKey(_normKey(p.exe)),
                  onSelected: (v) =>
                      v ? _allowExe(p.exe, p.label) : _removeExe(p.exe),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Divider(height: 1, color: context.line),
          const SizedBox(height: 4),
          _Disclosure(
            title: 'Pick from a PC',
            summary: _scannedApps == null
                ? 'scan installed apps'
                : '${allScanned.length} apps scanned',
            open: _scanOpen,
            onToggle: () => setState(() => _scanOpen = !_scanOpen),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Scan apps from PC panel
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.apps_rounded,
                          size: 18,
                          color: context.pal.accent,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Scan installed apps',
                          style: context.tt.labelLarge,
                        ),
                      ],
                    ),
                    if (onlinePcs.isNotEmpty)
                      DropdownButton<int>(
                        value: scanTarget,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final d in onlinePcs)
                            DropdownMenuItem<int>(
                              value: d['id'] as int,
                              child: Text(deviceLabel(d)),
                            ),
                        ],
                        onChanged: _scanning
                            ? null
                            : (v) => setState(() => _scanDeviceId = v),
                      ),
                    AppButton(
                      _scannedApps == null
                          ? 'Scan apps from PC'
                          : 'Rescan PC apps',
                      icon: Icons.radar_rounded,
                      variant: BtnVariant.secondary,
                      compact: true,
                      busy: _scanning,
                      onPressed: onlinePcs.isEmpty || _scanning
                          ? null
                          : () => _scanPcApps(scanTarget),
                    ),
                    if (_scannedDeviceName != null)
                      Text(
                        'Scanned from $_scannedDeviceName (${allScanned.length} apps)',
                        style: context.tt.bodySmall?.copyWith(
                          color: context.cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                // Live foreground apps + running executables detected on online target PC(s)
                Builder(
                  builder: (context) {
                    final liveExes = <String>{};
                    for (final d in onlinePcs) {
                      if (_picked.isEmpty || _picked.contains(d['id'])) {
                        final fg = '${d['foregroundApp'] ?? ''}'.trim();
                        if (fg.isNotEmpty &&
                            !_ignoredProcExes.contains(fg.toLowerCase())) {
                          liveExes.add(fg);
                        }
                      }
                    }
                    for (final x in _runningExes) {
                      liveExes.add(x);
                    }
                    if (liveExes.isEmpty) return const SizedBox.shrink();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 10),
                        Text(
                          'Running on PC now (tap to allow)',
                          style: context.tt.labelMedium?.copyWith(
                            color: context.cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final exe in liveExes.take(18))
                              FilterChip(
                                avatar: Icon(
                                  _allowed.containsKey(_normKey(exe))
                                      ? Icons.check_rounded
                                      : Icons.play_arrow_rounded,
                                  size: 15,
                                ),
                                label: Text(
                                  exe,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                selected: _allowed.containsKey(_normKey(exe)),
                                onSelected: (v) =>
                                    v ? _allowExe(exe, exe) : _removeExe(exe),
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
                if (_scannedApps != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _scanQuery,
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search),
                            hintText:
                                'Search ${allScanned.length} scanned apps by name, publisher, or .exe',
                            isDense: true,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final c in ['All', ...kSoftwareCategories])
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(
                                '$c${c == 'All'
                                    ? ' (${allScanned.length})'
                                    : counts.containsKey(c)
                                    ? ' (${counts[c]})'
                                    : ''}',
                              ),
                              selected: _scanCat == c,
                              onSelected: (_) => setState(() => _scanCat = c),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    height: 280,
                    decoration: BoxDecoration(
                      border: Border.all(color: context.line),
                      borderRadius: BorderRadius.circular(Radii.md),
                    ),
                    child: filtered.isEmpty
                        ? const Center(
                            child: Text('No scanned app matches this filter.'),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            itemCount: filtered.length,
                            separatorBuilder: (_, _) =>
                                Divider(height: 1, color: context.line),
                            itemBuilder: (_, i) {
                              final app = filtered[i];
                              final exe = _detectedExeForApp(app);
                              final isAllowed =
                                  exe != null &&
                                  _allowed.containsKey(_normKey(exe));
                              final iconKey = app['iconKey'];
                              return ListTile(
                                dense: true,
                                onTap: () => _toggleScannedApp(app),
                                leading:
                                    (iconKey is String && iconKey.isNotEmpty)
                                    ? ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: Image.network(
                                          '${Api.I.baseUrl}/api/software/icons/$iconKey',
                                          headers: {
                                            'Authorization':
                                                'Bearer ${Api.I.token}',
                                          },
                                          width: 28,
                                          height: 28,
                                          cacheWidth: 56,
                                          errorBuilder: (_, _, _) => const Icon(
                                            Icons.apps_rounded,
                                            size: 22,
                                          ),
                                        ),
                                      )
                                    : const Icon(Icons.apps_rounded, size: 22),
                                title: Text(
                                  '${app['name']}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  exe != null
                                      ? '$exe${app['publisher'] != null ? ' · ${app['publisher']}' : ''}'
                                      : 'No .exe detected automatically — click to enter .exe name',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: exe != null
                                        ? context.cs.onSurfaceVariant
                                        : context.pal.warning,
                                  ),
                                ),
                                trailing: isAllowed
                                    ? AppButton(
                                        'Allowed',
                                        icon: Icons.check_rounded,
                                        variant: BtnVariant.secondary,
                                        compact: true,
                                        onPressed: () => _toggleScannedApp(app),
                                      )
                                    : AppButton(
                                        'Allow',
                                        icon: Icons.add_rounded,
                                        variant: BtnVariant.outline,
                                        compact: true,
                                        onPressed: () => _toggleScannedApp(app),
                                      ),
                              );
                            },
                          ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: AppField(
                  'Add custom program (.exe)',
                  controller: _customExe,
                  hint: 'e.g. idea64.exe, eclipse.exe, codeblocks.exe',
                  onSubmitted: (_) => _addCustomExes(),
                ),
              ),
              const SizedBox(width: 8),
              AppButton(
                'Add program',
                icon: Icons.add_rounded,
                variant: BtnVariant.secondary,
                onPressed: _addCustomExes,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStartBar(BuildContext context, int selectedOnlineCount) {
    final mins = int.tryParse(_minutes.text.trim()) ?? 0;
    return AppCard(
      muted: true,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _picked.isEmpty
                      ? 'Select at least one PC above to begin'
                      : 'Ready: ${_picked.length} PC(s) ($selectedOnlineCount online) · ${mins > 0 ? '$mins min' : 'no timer'}',
                  style: context.tt.titleSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  '${_allowed.isEmpty ? 'No apps allowed (closes everything)' : '${_allowed.length} app(s) allowed'} · ${_blockAi ? 'AI blocked' : 'AI allowed'} · ${_blockedSites.length} extra blocked site(s)',
                  style: context.tt.bodySmall?.copyWith(
                    color: context.cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          AppButton(
            'Start exam',
            icon: Icons.play_circle_outline_rounded,
            busy: _starting,
            onPressed: Api.I.isAdmin && !_starting ? _start : null,
          ),
        ],
      ),
    );
  }
}

class _Countdown extends StatefulWidget {
  final DateTime? endsAt;
  final int devices, locked;
  const _Countdown({
    required this.endsAt,
    required this.devices,
    required this.locked,
  });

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
      final s = widget.endsAt!
          .difference(DateTime.now())
          .inSeconds
          .clamp(0, 1 << 30);
      left =
          '${s ~/ 3600}:${(s ~/ 60 % 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')} left';
    }
    return Text(
      '$left  ·  ${widget.locked}/${widget.devices} PCs locked',
      style: context.tt.bodySmall,
    );
  }
}

/// Collapsible section header used for secondary details (progressive disclosure).
class _Disclosure extends StatelessWidget {
  final String title;
  final String? summary;
  final bool open;
  final VoidCallback onToggle;
  final Widget child;
  const _Disclosure({
    required this.title,
    this.summary,
    required this.open,
    required this.onToggle,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(Radii.sm),
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Icon(
                  open
                      ? Icons.expand_more_rounded
                      : Icons.chevron_right_rounded,
                  size: 20,
                  color: context.cs.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(title, style: context.tt.titleSmall),
                if (summary != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      summary!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.tt.bodySmall?.copyWith(
                        color: context.cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: child,
          ),
      ],
    );
  }
}
