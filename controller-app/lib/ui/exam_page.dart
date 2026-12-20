import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'exam_activity.dart';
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

  /// Program names typed in for scanned apps whose program the agent could not find, by app (kept across scans).
  static const _manualExeKey = 'urdms_exam_manual_exes_v1';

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

  // App scanning: one result per scanned PC, always a PC the teacher selected in step 1.
  int? _scanDeviceId;
  final Set<int> _scanning = {};
  final Map<int, _PcScan> _scans = {};
  int? _viewScanId;
  Map<String, String> _tags = {};
  String _scanCat = 'All';

  /// Top tabs: 0 = PCs (running) / set up, 1 = activity log. [_logPc] filters the log to one PC.
  int _tab = 0;
  int? _logPc;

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
    _loadManualExes();
    _reload();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _reload());
    _sub = Live.I.events.listen((m) {
      if (m['type'] == 'exam_violation' && mounted) {
        final next = [Map<String, dynamic>.from(m), ..._feed];
        if (next.length > 1000) next.removeRange(1000, next.length);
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
      if (_defaults.isEmpty) {
        _defaults = Map<String, dynamic>.from(
          await Api.I.get('/api/exam/defaults') as Map,
        );
      }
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

  /// App identity for remembered program names: the name without version numbers or "(x64)"-style notes.
  static String _appIdent(Map app) => '${app['name'] ?? ''}'
      .toLowerCase()
      .replaceAll(RegExp(r'\(.*?\)'), ' ')
      .replaceAll(RegExp(r'\bv?\d+([._-]\d+)*\b'), ' ')
      .replaceAll(RegExp(r'[^a-z0-9+]+'), ' ')
      .trim();

  final Map<String, String> _manualExe = {};

  Future<void> _loadManualExes() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_manualExeKey);
      if (raw == null || raw.isEmpty || !mounted) return;
      setState(() {
        _manualExe.addAll({
          for (final e in (jsonDecode(raw) as Map).entries)
            '${e.key}': '${e.value}',
        });
      });
    } catch (_) {}
  }

  Future<void> _saveManualExes() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_manualExeKey, jsonEncode(_manualExe));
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

  /// Programs running on the PC whose scan is shown (to match apps the agent found no program for).
  List<String> get _viewRunning => _scans[_viewScanId]?.running ?? const [];

  /// The program to allow for a scanned app: what you typed for it, what the agent found, a well-known name,
  /// or a running program named like the app. Null when none is known.
  String? _detectedExeForApp(
    Map<String, dynamic> app, [
    List<String>? running,
  ]) {
    final manual = _manualExe[_appIdent(app)];
    if (manual != null && manual.isNotEmpty) return manual;
    final direct = '${app['exeName'] ?? ''}'.trim();
    if (direct.isNotEmpty) return direct;
    final nameLow = '${app['name'] ?? ''}'.toLowerCase();
    for (final e in _fallbackExeHints.entries) {
      if (nameLow.contains(e.key)) return e.value;
    }
    final want = _appIdent(app).replaceAll(' ', '');
    for (final exe in running ?? _viewRunning) {
      final stem = exe
          .toLowerCase()
          .replaceAll(RegExp(r'\.exe$'), '')
          .replaceAll(RegExp(r'[^a-z0-9+]'), '');
      if (stem.length >= 4 &&
          want.length >= 4 &&
          (want == stem || want.startsWith(stem) || stem.startsWith(want))) {
        return exe;
      }
    }
    return null;
  }

  /// All programs a scanned app stands for: Office is Word, Excel, PowerPoint, ...; most apps are one program.
  List<String> _exesForApp(Map<String, dynamic> app, [List<String>? running]) {
    if (_manualExe[_appIdent(app)] == null) {
      final many = [
        for (final e in (app['exeNames'] as List? ?? const [])) '$e',
      ];
      if (many.length > 1) return many;
    }
    final one = _detectedExeForApp(app, running);
    return one == null ? const [] : [one];
  }

  bool _appAllowed(Map<String, dynamic> app) {
    final exes = _exesForApp(app);
    return exes.isNotEmpty &&
        exes.every((e) => _allowed.containsKey(_normKey(e)));
  }

  /// Scans one selected, online PC: its installed apps and what is running on it now.
  Future<void> _scanPcApps(int id) async {
    final dev = Live.I.sortedDevices
        .where((d) => d['id'] == id && d['online'] == true)
        .firstOrNull;
    if (dev == null || !_picked.contains(id)) {
      toast(
        context,
        'Choose one of the selected, online PCs to scan.',
        error: true,
      );
      return;
    }
    final name = deviceLabel(dev);
    setState(() {
      _scanning.add(id);
      _scanDeviceId = id;
    });
    try {
      try {
        final t = await Api.I.get('/api/software/tags');
        _tags = {
          for (final e in (t['tags'] as Map).entries) '${e.key}': '${e.value}',
        };
      } catch (_) {}
      if (!mounted) return;
      Future<Map<String, dynamic>?> fetchProcs() async {
        try {
          return await Api.I.command(id, 'list_processes', {'limit': 80}, 20);
        } catch (_) {
          return null;
        }
      }

      final results = await Future.wait<dynamic>([
        guard(context, () => Api.I.command(id, 'list_apps', {}, 60)),
        fetchProcs(),
      ]);
      if (!mounted) return;
      final r = results[0];
      final pr = results[1];
      final seen = <String>{};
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
            if (_ignoredProcExes.contains(low) || !seen.add(low)) continue;
            running.add(exe);
          }
        } catch (_) {}
      }
      if (r != null && r['status'] == 'OK') {
        final apps = [
          for (final a in jsonDecode(r['output']) as List)
            Map<String, dynamic>.from(a as Map),
        ];
        apps.sort((a, b) {
          final ea = _detectedExeForApp(a, running) != null ? 0 : 1;
          final eb = _detectedExeForApp(b, running) != null ? 0 : 1;
          if (ea != eb) return ea - eb;
          return '${a['name']}'.toLowerCase().compareTo(
            '${b['name']}'.toLowerCase(),
          );
        });
        setState(() {
          _scans[id] = _PcScan(
            name: name,
            apps: apps,
            running: running,
            at: DateTime.now(),
          );
          _viewScanId = id;
          _scanCat = 'All';
          _scanOpen = true;
        });
        toast(context, 'Scanned ${apps.length} apps on $name');
      } else if (r != null) {
        toast(context, 'Scan of $name failed: ${r['output']}', error: true);
      }
    } catch (e) {
      if (mounted) toast(context, 'Scan of $name failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _scanning.remove(id));
    }
  }

  Future<void> _toggleScannedApp(Map<String, dynamic> app) async {
    final name = '${app['name'] ?? ''}'.trim();
    final exes = _exesForApp(app);
    if (exes.isEmpty) {
      await _enterExeForApp(app);
      return;
    }
    if (_appAllowed(app)) {
      for (final e in exes) {
        _removeExe(e);
      }
    } else {
      for (final e in exes) {
        _allowExe(
          e,
          exes.length > 1
              ? '$name: ${e.toLowerCase().replaceAll('.exe', '')}'
              : name,
        );
      }
    }
  }

  /// Asks for the program of an app (when none was found, or to correct it), remembers it for this app on every
  /// later scan, and allows it.
  Future<void> _enterExeForApp(Map<String, dynamic> app) async {
    final name = '${app['name'] ?? ''}'.trim();
    final current = _detectedExeForApp(app);
    final guess =
        current ?? '${_appIdent(app).split(' ').firstOrNull ?? ''}.exe';
    final entered = await prompt(
      context,
      'Program for $name',
      label:
          'Program file name, e.g. ${guess == '.exe' ? 'app.exe' : guess} (see "Running now" above, or Task Manager > Details)',
      initial: guess == '.exe' ? '' : guess,
    );
    if (entered == null || !mounted) return;
    final exe = _cleanExe(entered);
    if (exe.isEmpty) return;
    if (current != null && _normKey(current) != _normKey(exe)) {
      _removeExe(current);
    }
    setState(() => _manualExe[_appIdent(app)] = exe);
    unawaited(_saveManualExes());
    _allowExe(exe, name);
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
    )) {
      return;
    }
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
    )) {
      return;
    }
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

  void _openLog(int? pcId) => setState(() {
    _logPc = pcId;
    _tab = 1;
  });

  // ------------------------------------------------------------------ monitoring

  Widget _monitor(Map<String, dynamic> s) {
    final devs = (s['devices'] as List).cast<Map>();
    final pad = pagePadding(context);
    final pcs = [
      for (final d in devs)
        (id: d['id'] as int, name: '${d['name'] ?? 'PC ${d['id']}'}'),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(pad.left, pad.top, pad.right, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _examHeader(s, devs),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: ValueListenableBuilder<List<Map<String, dynamic>>>(
              valueListenable: _feedN,
              builder: (_, feed, _) {
                final alerts = feed
                    .where((v) => v['severity'] != 'info')
                    .length;
                return AppTabs(
                  labels: [
                    'PCs (${devs.length})',
                    alerts > 0
                        ? 'Activity log ($alerts alerts)'
                        : 'Activity log',
                  ],
                  index: _tab,
                  onChanged: (i) => setState(() => _tab = i),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _tab == 0
                ? _seatGrid(s, devs)
                : Padding(
                    padding: EdgeInsets.only(bottom: pad.bottom),
                    child: ExamActivityLog(
                      feed: _feedN,
                      pcs: pcs,
                      selectedPc: _logPc,
                      onSelectPc: (id) => setState(() => _logPc = id),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// Exam title, live status badges, the clock and the End button.
  Widget _examHeader(Map<String, dynamic> s, List<Map> devs) {
    final endsAt = DateTime.tryParse('${s['endsAt'] ?? ''}')?.toLocal();
    final startedAt = DateTime.tryParse('${s['startedAt'] ?? ''}')?.toLocal();
    final online = devs.where((d) => d['online'] == true).length;
    final locked = devs.where((d) => d['locked'] == true).length;
    final offline = devs.length - online;
    final cfg = (s['config'] as Map?) ?? const {};
    final apps = (cfg['allowedApps'] as List?)?.length ?? 0;
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final by = '${s['startedBy'] ?? ''}';

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                '${s['title']}',
                style: context.tt.titleLarge,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 10),
            const AppBadge('In progress', tone: BadgeTone.danger, dot: true),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          [
            if (startedAt != null)
              'Started ${_two(startedAt.hour)}:${_two(startedAt.minute)}',
            if (by.isNotEmpty) 'by $by',
          ].join(' '),
          style: context.tt.bodySmall,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            AppBadge(
              '$locked of ${devs.length} PCs locked',
              icon: Icons.lock_rounded,
              tone: locked == devs.length
                  ? BadgeTone.success
                  : BadgeTone.warning,
            ),
            if (offline > 0)
              AppBadge(
                '$offline offline',
                icon: Icons.cloud_off_rounded,
                tone: BadgeTone.danger,
              ),
            ValueListenableBuilder<List<Map<String, dynamic>>>(
              valueListenable: _feedN,
              builder: (_, feed, _) {
                final n = feed.where((v) => v['severity'] != 'info').length;
                return n == 0
                    ? const AppBadge(
                        'No alerts',
                        icon: Icons.verified_user_outlined,
                        tone: BadgeTone.success,
                      )
                    : InkWell(
                        onTap: () => _openLog(null),
                        child: AppBadge(
                          '$n alert${n == 1 ? '' : 's'}',
                          icon: Icons.gpp_maybe_rounded,
                          tone: BadgeTone.danger,
                        ),
                      );
              },
            ),
            AppBadge(
              apps == 0
                  ? 'No apps allowed'
                  : '$apps app${apps == 1 ? '' : 's'} allowed',
              icon: Icons.apps_rounded,
            ),
          ],
        ),
      ],
    );
    final end = Api.I.isAdmin
        ? AppButton(
            'End exam',
            icon: Icons.stop_circle_outlined,
            variant: BtnVariant.destructive,
            onPressed: () => _end(s),
          )
        : const SizedBox.shrink();
    final icon = Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: context.pal.danger.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: Icon(Icons.shield_rounded, color: context.pal.danger),
    );
    return AppCard(
      child: narrow
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    icon,
                    const SizedBox(width: 12),
                    Expanded(child: info),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: _ExamClock(startedAt: startedAt, endsAt: endsAt),
                    ),
                    end,
                  ],
                ),
              ],
            )
          : Row(
              children: [
                icon,
                const SizedBox(width: 14),
                Expanded(child: info),
                const SizedBox(width: 20),
                _ExamClock(startedAt: startedAt, endsAt: endsAt),
                const SizedBox(width: 20),
                end,
              ],
            ),
    );
  }

  /// One card per PC (seat): live screen, name, lock state, alert count.
  Widget _seatGrid(Map<String, dynamic> s, List<Map> devs) {
    if (devs.isEmpty) {
      return const EmptyState(
        Icons.desktop_windows_outlined,
        'No PCs are left in this exam.',
      );
    }
    return ValueListenableBuilder<List<Map<String, dynamic>>>(
      valueListenable: _feedN,
      builder: (_, feed, _) {
        final alerts = <int, int>{};
        final latest = <int, Map<String, dynamic>>{};
        for (final v in feed) {
          final id = v['deviceId'];
          if (id is! int || v['severity'] == 'info') continue;
          alerts.update(id, (x) => x + 1, ifAbsent: () => 1);
          latest.putIfAbsent(id, () => v); // the feed is newest first
        }
        return GridView.builder(
          padding: const EdgeInsets.only(bottom: 24),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 320,
            childAspectRatio: 1.22,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemCount: devs.length,
          itemBuilder: (_, i) {
            final d = devs[i];
            final id = d['id'] as int;
            return RepaintBoundary(
              child: _seatCard(s, d, alerts[id] ?? 0, latest[id]),
            );
          },
        );
      },
    );
  }

  Widget _seatCard(
    Map<String, dynamic> s,
    Map d,
    int alerts,
    Map<String, dynamic>? last,
  ) {
    final id = d['id'] as int;
    final online = d['online'] == true;
    final locked = d['locked'] == true;
    final (status, color) = !online
        ? ('Offline', context.pal.danger)
        : locked
        ? ('Locked', context.pal.success)
        : ('Locking…', context.pal.warning);
    return ExamPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  color: const Color(0xFF05070C),
                  child: online
                      ? ThumbBuilder(
                          id: id,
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
                            size: 30,
                          ),
                        ),
                ),
                if (alerts > 0)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Material(
                      color: context.pal.danger,
                      borderRadius: BorderRadius.circular(Radii.sm),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(Radii.sm),
                        onTap: () => _openLog(id),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.gpp_maybe_rounded,
                                size: 14,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '$alerts',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${d['name']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.tt.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        last == null
                            ? status
                            : '$status · ${examEventLabel('${last['kind']}').title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.tt.bodySmall?.copyWith(
                          color: last == null
                              ? color
                              : context.cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Activity for this PC',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.receipt_long_outlined, size: 18),
                  onPressed: () => _openLog(id),
                ),
                if (Api.I.isAdmin)
                  IconButton(
                    tooltip: 'Release this PC from the exam',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.lock_open_rounded, size: 18),
                    onPressed: () => _release(s, d),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ setup UI

  Widget _setup() {
    final last = _sessions.isEmpty ? null : _sessions.first;
    final wide = MediaQuery.sizeOf(context).width >= 960;
    final pad = pagePadding(context);
    final header = PageHeader(
      'Exam mode',
      subtitle: 'Lock lab PCs to the apps you allow, block AI tools, and watch every PC live.',
      actions: [
        AppTabs(
          labels: const ['Set up', 'Activity log'],
          index: _tab,
          onChanged: (i) => setState(() => _tab = i),
        ),
        if (_tab == 0)
          AppButton(
            'Save profile',
            icon: Icons.bookmark_add_outlined,
            variant: BtnVariant.outline,
            compact: true,
            onPressed: _saveCurrentProfile,
          ),
      ],
    );

    if (_tab == 1) {
      return Padding(
        padding: pad,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(
              child: ExamActivityLog(
                feed: _feedN,
                pcs: const [],
                selectedPc: _logPc,
                onSelectPc: (id) => setState(() => _logPc = id),
                title: last == null
                    ? 'Recent exam activity'
                    : 'Last exam: ${last['title']}',
              ),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: pad,
      children: [
        header,
        if (_profiles.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Saved profiles',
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
          const SizedBox(height: 14),
        ],

        // 1. PCs (seats)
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
        const SizedBox(height: 14),

        // 2. Details + 3. blocks
        RepaintBoundary(
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 6, child: _buildBasicsCard(context)),
                    const SizedBox(width: 14),
                    Expanded(flex: 5, child: _buildSitesCard(context)),
                  ],
                )
              : Column(
                  children: [
                    _buildBasicsCard(context),
                    const SizedBox(height: 14),
                    _buildSitesCard(context),
                  ],
                ),
        ),
        const SizedBox(height: 14),

        // 4. Allowed apps + per-PC scanner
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

        ListenableBuilder(
          listenable: Live.I,
          builder: (context, _) => _buildStartBar(
            context,
            Live.I.sortedDevices
                .where((d) => _picked.contains(d['id']) && d['online'] == true)
                .length,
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
          ? '${onlinePcs.length} of ${devices.length} PCs are online. Tap a PC to add it to the exam.'
          : '${_picked.length} selected, $selectedOnlineCount online. Offline PCs lock as soon as they reconnect.',
      trailing: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          AppButton(
            'All online',
            icon: Icons.done_all_rounded,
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
              onPressed: () => setState(_picked.clear),
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (labs.isEmpty)
            Text('No PCs paired yet.', style: context.tt.bodySmall),
          for (final e in labs.entries) ...[
            Row(
              children: [
                Text(e.key, style: context.tt.titleSmall),
                const SizedBox(width: 8),
                AppBadge(
                  '${e.value.where((d) => d['online'] == true).length}/${e.value.length} online',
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
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final d in e.value)
                  _SeatTile(
                    name: deviceLabel(d),
                    online: d['online'] == true,
                    selected: _picked.contains(d['id']),
                    onTap: () => setState(() {
                      final id = d['id'] as int;
                      if (!_picked.remove(id)) _picked.add(id);
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 14),
          ],
        ],
      ),
    );
  }

  /// A labelled row of quick choices plus a small number box for any other value.
  Widget _optionRow(
    String label,
    IconData icon,
    TextEditingController c,
    List<(int, String)> options,
    String unit,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 16, color: context.cs.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(label, style: context.tt.labelLarge),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final (v, text) in options)
              ChoiceChip(
                label: Text(text),
                selected: c.text.trim() == '$v',
                onSelected: (_) => setState(() => c.text = '$v'),
              ),
            SizedBox(
              width: 96,
              child: TextField(
                controller: c,
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(isDense: true, suffixText: unit),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBasicsCard(BuildContext context) {
    return AppCard(
      title: '2. Exam details',
      description: 'Name, time limit and browser tabs.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppField(
            'Exam title',
            controller: _title,
            hint: 'e.g. CSE-101 Midterm',
          ),
          const SizedBox(height: 16),
          _optionRow('Time limit', Icons.timer_outlined, _minutes, const [
            (30, '30 min'),
            (60, '1 hour'),
            (90, '1.5 hours'),
            (120, '2 hours'),
            (0, 'No limit'),
          ], 'min'),
          const SizedBox(height: 16),
          _optionRow('Browser tabs', Icons.tab_outlined, _tabs, const [
            (1, '1 tab'),
            (3, '3 tabs'),
            (0, 'No limit'),
          ], 'tabs'),
          const SizedBox(height: 8),
          _Disclosure(
            title: 'More options',
            summary: 'start page, note for students',
            open: _moreOpen,
            onToggle: () => setState(() => _moreOpen = !_moreOpen),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppField(
                  'Open when the exam starts (optional)',
                  controller: _launch,
                  hint: 'https://exam.example.edu  or  chrome.exe https://exam.example.edu',
                ),
                const SizedBox(height: 10),
                AppField(
                  'Note shown to students (optional)',
                  controller: _notice,
                  maxLines: 2,
                  hint: 'e.g. Stay on the exam window.',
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
    // Scanning only ever targets one of the PCs the teacher selected in step 1.
    final pickedOnline = onlinePcs
        .where((d) => _picked.contains(d['id']))
        .toList();
    final int? scanTarget = pickedOnline.any((d) => d['id'] == _scanDeviceId)
        ? _scanDeviceId
        : pickedOnline.length == 1
        ? pickedOnline.first['id'] as int
        : null;
    final viewId = _scans.containsKey(_viewScanId)
        ? _viewScanId
        : _scans.keys.firstOrNull;
    final busy = scanTarget != null && _scanning.contains(scanTarget);

    return AppCard(
      title: '4. Allowed apps',
      description: 'Only these programs stay open. Everything else is closed during the exam.',
      trailing: AppBadge(
        _allowed.isEmpty ? 'None yet' : '${_allowed.length} allowed',
        tone: _allowed.isEmpty ? BadgeTone.warning : BadgeTone.accent,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_allowed.isEmpty)
            _note(
              Icons.info_outline_rounded,
              'No apps allowed yet: every user program on the PCs will be closed.',
              context.pal.warning,
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in _allowed.values)
                  InputChip(
                    avatar: Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: context.pal.success,
                    ),
                    label: Text(e.label),
                    tooltip: e.exe,
                    onDeleted: () => _removeExe(e.exe),
                  ),
              ],
            ),
          const SizedBox(height: 14),
          Text(
            'Common apps',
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
          const SizedBox(height: 10),
          Divider(height: 1, color: context.line),
          const SizedBox(height: 4),
          _Disclosure(
            title: 'Pick from a PC',
            summary: _scans.isEmpty
                ? 'see the apps installed on one of the selected PCs'
                : '${_scans.length} PC${_scans.length == 1 ? '' : 's'} scanned',
            open: _scanOpen,
            onToggle: () => setState(() => _scanOpen = !_scanOpen),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (pickedOnline.isEmpty)
                  _note(
                    Icons.touch_app_outlined,
                    _picked.isEmpty
                        ? 'Select PCs in step 1 first, then scan one of them to pick from its installed apps.'
                        : 'None of the selected PCs is online. Scanning needs an online PC.',
                    context.cs.onSurfaceVariant,
                  )
                else
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          border: Border.all(color: context.line),
                          borderRadius: BorderRadius.circular(Radii.md),
                        ),
                        child: DropdownButton<int>(
                          value: scanTarget,
                          hint: const Text('Choose a selected PC'),
                          underline: const SizedBox.shrink(),
                          items: [
                            for (final d in pickedOnline)
                              DropdownMenuItem<int>(
                                value: d['id'] as int,
                                child: Text(deviceLabel(d)),
                              ),
                          ],
                          onChanged: (v) => setState(() => _scanDeviceId = v),
                        ),
                      ),
                      AppButton(
                        scanTarget != null && _scans.containsKey(scanTarget)
                            ? 'Scan again'
                            : 'Scan apps',
                        icon: Icons.radar_rounded,
                        variant: BtnVariant.secondary,
                        compact: true,
                        busy: busy,
                        onPressed: scanTarget == null || busy
                            ? null
                            : () => _scanPcApps(scanTarget),
                      ),
                      if (scanTarget == null)
                        Text(
                          'Choose which PC to scan.',
                          style: context.tt.bodySmall,
                        ),
                    ],
                  ),
                if (viewId != null) ...[
                  const SizedBox(height: 12),
                  if (_scans.length > 1) ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final e in _scans.entries)
                          InputChip(
                            avatar: const Icon(
                              Icons.desktop_windows_outlined,
                              size: 16,
                            ),
                            label: Text(
                              '${e.value.name} · ${e.value.apps.length} apps',
                            ),
                            selected: e.key == viewId,
                            showCheckmark: false,
                            onPressed: () =>
                                setState(() => _viewScanId = e.key),
                            onDeleted: () =>
                                setState(() => _scans.remove(e.key)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                  _scanResults(context, viewId, _scans[viewId]!, onlinePcs),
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
                  'Add a program by .exe name',
                  controller: _customExe,
                  hint: 'e.g. idea64.exe, eclipse.exe, codeblocks.exe',
                  onSubmitted: (_) => _addCustomExes(),
                ),
              ),
              const SizedBox(width: 8),
              AppButton(
                'Add',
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

  Widget _note(IconData icon, String text, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: context.tt.bodySmall?.copyWith(color: color),
          ),
        ),
      ],
    ),
  );

  /// The scanned app list of one PC, labelled with that PC's name.
  Widget _scanResults(
    BuildContext context,
    int id,
    _PcScan scan,
    List<Map<String, dynamic>> onlinePcs,
  ) {
    final counts = <String, int>{};
    for (final a in scan.apps) {
      counts.update(categoryOf(a, _tags), (v) => v + 1, ifAbsent: () => 1);
    }
    final q = _scanQuery.text.trim().toLowerCase();
    final filtered = scan.apps.where((a) {
      if (_scanCat != 'All' && categoryOf(a, _tags) != _scanCat) return false;
      if (q.isEmpty) return true;
      return '${a['name']} ${a['publisher'] ?? ''} ${a['exeName'] ?? ''}'
          .toLowerCase()
          .contains(q);
    }).toList();
    final live = <String>{...scan.running};
    final dev = onlinePcs.where((d) => d['id'] == id).firstOrNull;
    final fg = '${dev?['foregroundApp'] ?? ''}'.trim();
    if (fg.isNotEmpty && !_ignoredProcExes.contains(fg.toLowerCase())) {
      live.add(fg);
    }
    final at = scan.at;

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: context.line),
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.desktop_windows_outlined,
                size: 18,
                color: context.pal.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Apps on ${scan.name}',
                  style: context.tt.titleSmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '${scan.apps.length} apps · scanned ${_two(at.hour)}:${_two(at.minute)}',
                style: context.tt.bodySmall,
              ),
            ],
          ),
          if (live.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Running on ${scan.name} now (tap to allow)',
              style: context.tt.labelMedium?.copyWith(
                color: context.cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final exe in live.take(18))
                  FilterChip(
                    label: Text(exe, style: const TextStyle(fontSize: 12)),
                    selected: _allowed.containsKey(_normKey(exe)),
                    onSelected: (v) =>
                        v ? _allowExe(exe, exe) : _removeExe(exe),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            controller: _scanQuery,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded, size: 18),
              hintText: 'Search apps on ${scan.name}',
              isDense: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final c in ['All', ...kSoftwareCategories])
                  if (c == 'All' || counts.containsKey(c))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(
                          '$c (${c == 'All' ? scan.apps.length : counts[c]})',
                        ),
                        selected: _scanCat == c,
                        onSelected: (_) => setState(() => _scanCat = c),
                      ),
                    ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 280,
            child: filtered.isEmpty
                ? Center(
                    child: Text(
                      'No app matches this filter.',
                      style: context.tt.bodySmall,
                    ),
                  )
                : ListView.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: context.line),
                    itemBuilder: (_, i) {
                      final app = filtered[i];
                      final exes = _exesForApp(app);
                      final exe = exes.firstOrNull;
                      final manual = _manualExe.containsKey(_appIdent(app));
                      final noProgram = exe == null && app['noProgram'] == true;
                      final isAllowed = _appAllowed(app);
                      final iconKey = app['iconKey'];
                      return ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        onTap: () => _toggleScannedApp(app),
                        onLongPress: () => _enterExeForApp(app),
                        leading: (iconKey is String && iconKey.isNotEmpty)
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.network(
                                  '${Api.I.baseUrl}/api/software/icons/$iconKey',
                                  headers: {
                                    'Authorization': 'Bearer ${Api.I.token}',
                                  },
                                  width: 28,
                                  height: 28,
                                  cacheWidth: 56,
                                  errorBuilder: (_, _, _) =>
                                      const Icon(Icons.apps_rounded, size: 22),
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
                              ? '${exes.join(', ')}${manual ? '  (entered by you)' : ''}'
                              : noProgram
                              ? 'Runtime or system component: no program to allow'
                              : 'Program not found: tap to enter it',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: exe != null || noProgram
                                ? context.cs.onSurfaceVariant
                                : context.pal.warning,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (exe != null)
                              IconButton(
                                tooltip: 'Change the program',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                onPressed: () => _enterExeForApp(app),
                              ),
                            AppButton(
                              isAllowed ? 'Allowed' : 'Allow',
                              icon: isAllowed
                                  ? Icons.check_rounded
                                  : Icons.add_rounded,
                              variant: isAllowed
                                  ? BtnVariant.secondary
                                  : BtnVariant.outline,
                              compact: true,
                              onPressed: () => _toggleScannedApp(app),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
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

String _two(int n) => n.toString().padLeft(2, '0');

/// Result of scanning one PC.
class _PcScan {
  final String name;
  final List<Map<String, dynamic>> apps;
  final List<String> running;
  final DateTime at;
  const _PcScan({
    required this.name,
    required this.apps,
    required this.running,
    required this.at,
  });
}

/// A selectable PC "seat" in the setup grid.
class _SeatTile extends StatelessWidget {
  final String name;
  final bool online, selected;
  final VoidCallback onTap;
  const _SeatTile({
    required this.name,
    required this.online,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accent = context.pal.accent;
    return SizedBox(
      width: 156,
      child: Material(
        color: selected
            ? accent.withValues(alpha: 0.10)
            : context.cs.surfaceContainer.withValues(alpha: 0.4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          side: BorderSide(
            color: selected ? accent : context.line,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.md),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 8, 9),
            child: Row(
              children: [
                Icon(
                  Icons.desktop_windows_outlined,
                  size: 20,
                  color: selected ? accent : context.cs.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.tt.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: online
                                  ? context.pal.success
                                  : context.cs.onSurfaceVariant.withValues(
                                      alpha: 0.5,
                                    ),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            online ? 'Online' : 'Offline',
                            style: context.tt.bodySmall,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 120),
                  opacity: selected ? 1 : 0,
                  child: Icon(
                    Icons.check_circle_rounded,
                    size: 18,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Time left (or elapsed, with no time limit) with a thin progress bar.
class _ExamClock extends StatefulWidget {
  final DateTime? startedAt, endsAt;
  const _ExamClock({required this.startedAt, required this.endsAt});

  @override
  State<_ExamClock> createState() => _ExamClockState();
}

class _ExamClockState extends State<_ExamClock> {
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

  static String _fmt(int s) {
    final h = s ~/ 3600, m = s ~/ 60 % 60, sec = s % 60;
    return h > 0 ? '$h:${_two(m)}:${_two(sec)}' : '${_two(m)}:${_two(sec)}';
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final end = widget.endsAt, start = widget.startedAt;
    final String big, label;
    double? progress;
    var color = context.cs.onSurface;
    if (end != null) {
      final left = end.difference(now).inSeconds.clamp(0, 1 << 30);
      big = _fmt(left);
      label = left == 0 ? 'time is up' : 'left';
      if (start != null) {
        final total = end.difference(start).inSeconds;
        if (total > 0) progress = (1 - left / total).clamp(0.0, 1.0);
      }
      if (left <= 300) color = context.pal.danger;
    } else {
      big = start == null
          ? '--:--'
          : _fmt(now.difference(start).inSeconds.clamp(0, 1 << 30));
      label = 'elapsed · no time limit';
    }
    return SizedBox(
      width: 180,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                big,
                style: context.mono(
                  size: 26,
                  weight: FontWeight.w600,
                  color: color,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  style: context.tt.bodySmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (progress != null) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                color: color == context.cs.onSurface
                    ? context.pal.accent
                    : color,
                backgroundColor: context.cs.surfaceContainer,
              ),
            ),
          ],
        ],
      ),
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
