import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/file_save.dart';
import '../../core/share/file_io.dart';
import '../../core/share/share_service.dart';
import '../kit.dart';
import '../theme.dart';
import '../widgets.dart';

/// Notices, assignments with hand-in, timetable, class folder and "I need help". Teachers (admin/operator) manage;
/// students read and hand in.
class ClassHubPage extends StatefulWidget {
  const ClassHubPage({super.key});
  @override
  State<ClassHubPage> createState() => _ClassHubPageState();
}

class _ClassHubPageState extends State<ClassHubPage> {
  int _tab = 0;
  final _tabs = const ['Notices', 'Assignments', 'Timetable', 'Class files', 'Help'];
  StreamSubscription? _ev;
  int _bump = 0;

  @override
  void initState() {
    super.initState();
    ShareService.I.attach();
    // Any class event from the server refreshes the visible list.
    _ev = ShareService.I.events.listen((e) {
      final t = e['type'] as String? ?? '';
      if (t.endsWith('_new') || t == 'help_update' || t == 'submission_new') {
        if (mounted) setState(() => _bump++);
      }
    });
  }

  @override
  void dispose() {
    _ev?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final teacher = Api.I.isOperator;
    final body = switch (_tab) {
      0 => NoticesTab(key: ValueKey('n$_bump'), teacher: teacher),
      1 => AssignmentsTab(key: ValueKey('a$_bump'), teacher: teacher),
      2 => TimetableTab(key: ValueKey('t$_bump'), teacher: teacher),
      3 => ClassFilesTab(key: ValueKey('f$_bump'), teacher: teacher),
      _ => HelpTab(key: ValueKey('h$_bump'), teacher: teacher),
    };
    return ListView(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 700 ? 16 : 28),
      children: [
        PageHeader('Class', subtitle: teacher ? 'Post notices and assignments, collect hand-ins, answer help requests.' : 'Notices, assignments, timetable and help from your teacher.'),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: AppTabs(labels: _tabs, index: _tab, onChanged: (i) => setState(() => _tab = i))),
        const SizedBox(height: 18),
        ConstrainedBox(constraints: const BoxConstraints(maxWidth: 900), child: body),
      ],
    );
  }
}

String _when(dynamic iso) {
  if (iso == null) return '';
  final d = DateTime.parse(iso.toString()).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

/// Small loader used by every tab: fetch, show spinner, retry on failure.
class _Loader<T> extends StatefulWidget {
  final Future<T> Function() load;
  final Widget Function(BuildContext, T, Future<void> Function() reload) builder;
  const _Loader({required this.load, required this.builder});
  @override
  State<_Loader<T>> createState() => _LoaderState<T>();
}

class _LoaderState<T> extends State<_Loader<T>> {
  T? _data;
  String? _err;
  @override
  void initState() {
    super.initState();
    _go();
  }

  Future<void> _go() async {
    try {
      final d = await widget.load();
      if (!mounted) return;
      setState(() {
        _data = d;
        _err = null;
      });
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_err != null) return EmptyState(Icons.cloud_off_rounded, _err!, actionLabel: 'Retry', onAction: _go);
    if (_data == null) return const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()));
    return widget.builder(context, _data as T, _go);
  }
}

// ----------------------------------------------------------------- notices

class NoticesTab extends StatelessWidget {
  final bool teacher;
  const NoticesTab({super.key, required this.teacher});

  @override
  Widget build(BuildContext context) => _Loader<List>(
        load: () async => await Api.I.get('/api/class/notices') as List,
        builder: (context, list, reload) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (teacher)
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton('Post a notice', icon: Icons.campaign_outlined, onPressed: () async {
                final t = TextEditingController(), b = TextEditingController();
                bool pin = false;
                final ok = await showAppDialog<bool>(context,
                    title: 'Post a notice',
                    body: StatefulBuilder(builder: (c, set) => Column(children: [
                          AppField('Title', controller: t, autofocus: true),
                          const SizedBox(height: 12),
                          AppField('Message', controller: b, maxLines: 5),
                          CheckboxListTile(contentPadding: EdgeInsets.zero, value: pin, title: const Text('Pin to the top'), onChanged: (v) => set(() => pin = v ?? false)),
                        ])),
                    actions: [
                      Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
                      Builder(builder: (c) => AppButton('Post', onPressed: () => Navigator.pop(c, true))),
                    ]);
                if (ok == true && context.mounted) {
                  await guard(context, () => Api.I.post('/api/class/notices', {'title': t.text, 'body': b.text, 'pinned': pin}), success: 'Posted');
                  reload();
                }
              }),
            ),
          if (teacher) const SizedBox(height: 14),
          if (list.isEmpty)
            const EmptyState(Icons.campaign_outlined, 'No notices yet.')
          else
            for (final n in list)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AppCard(
                  title: n['title'],
                  description: '${n['author']} · ${_when(n['createdAt'])}${n['pinned'] == true ? ' · pinned' : ''}',
                  trailing: teacher
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, size: 18),
                          onPressed: () async {
                            await guard(context, () => Api.I.delete('/api/class/notices/${n['id']}'));
                            reload();
                          })
                      : null,
                  child: SelectableText((n['body'] ?? '').toString(), style: context.tt.bodyMedium),
                ),
              ),
        ]),
      );
}

// ----------------------------------------------------------------- assignments

class AssignmentsTab extends StatelessWidget {
  final bool teacher;
  const AssignmentsTab({super.key, required this.teacher});

  Future<void> _create(BuildContext context, Future<void> Function() reload) async {
    final t = TextEditingController(), d = TextEditingController();
    DateTime? due = DateTime.now().add(const Duration(days: 7));
    final ok = await showAppDialog<bool>(context,
        title: 'New assignment',
        body: StatefulBuilder(builder: (c, set) => Column(children: [
              AppField('Title', controller: t, autofocus: true),
              const SizedBox(height: 12),
              AppField('Instructions', controller: d, maxLines: 4),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: AppButton(due == null ? 'No deadline' : 'Deadline: ${_when(due!.toUtc().toIso8601String())}', icon: Icons.event_outlined, variant: BtnVariant.outline, onPressed: () async {
                  final day = await showDatePicker(context: c, initialDate: due ?? DateTime.now(), firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 730)));
                  if (day == null || !c.mounted) return;
                  final tm = await showTimePicker(context: c, initialTime: const TimeOfDay(hour: 23, minute: 59));
                  if (tm != null) set(() => due = DateTime(day.year, day.month, day.day, tm.hour, tm.minute));
                }),
              ),
            ])),
        actions: [
          Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
          Builder(builder: (c) => AppButton('Create', onPressed: () => Navigator.pop(c, true))),
        ]);
    if (ok == true && context.mounted) {
      await guard(context, () => Api.I.post('/api/class/assignments', {'title': t.text, 'description': d.text, 'dueAt': due?.toUtc().toIso8601String()}), success: 'Assignment created');
      reload();
    }
  }

  Future<void> _submit(BuildContext context, Map a, Future<void> Function() reload) async {
    final files = await pickFiles();
    if (files.isEmpty) return;
    final f = files.first;
    final note = TextEditingController();
    if (!context.mounted) return;
    final ok = await showAppDialog<bool>(context,
        title: 'Hand in "${a['title']}"',
        description: '${f.name} · ${humanSize(f.size)}${a['mine'] != null ? '. This replaces your earlier hand-in.' : ''}',
        body: AppField('Note for the teacher (optional)', controller: note, maxLines: 2),
        actions: [
          Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
          Builder(builder: (c) => AppButton('Hand in', icon: Icons.upload_rounded, onPressed: () => Navigator.pop(c, true))),
        ]);
    if (ok == true && context.mounted) {
      final bytes = await f.read(0, f.size);
      if (!context.mounted) return;
      await guard(context, () => Api.I.upload('/api/class/assignments/${a['id']}/submit', f.name, bytes, {'note': note.text}), success: 'Handed in');
      reload();
    }
    await f.close();
  }

  Future<void> _showSubmissions(BuildContext context, Map a) async {
    final list = await guard(context, () => Api.I.get('/api/class/assignments/${a['id']}/submissions'));
    if (list == null || !context.mounted) return;
    await showAppDialog<void>(context,
        title: 'Hand-ins: ${a['title']}',
        width: 560,
        body: (list as List).isEmpty
            ? const Text('Nobody has handed in yet.')
            : Column(children: [
                for (final s in list)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${s['student']}${s['late'] == true ? '  (late)' : ''}'),
                    subtitle: Text('${s['name']} · ${humanSize(s['size'])} · ${_when(s['submittedAt'])}${s['note'] != null ? '\n${s['note']}' : ''}'),
                    trailing: IconButton(
                        icon: const Icon(Icons.download_rounded),
                        onPressed: () async {
                          final bytes = await guard(context, () => Api.I.downloadBytes('/api/class/submissions/${s['id']}/download'));
                          if (bytes != null) await saveDownloadedFile(s['name'], bytes);
                        }),
                  ),
              ]));
  }

  @override
  Widget build(BuildContext context) => _Loader<List>(
        load: () async => await Api.I.get('/api/class/assignments') as List,
        builder: (context, list, reload) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (teacher) Align(alignment: Alignment.centerLeft, child: AppButton('New assignment', icon: Icons.add_rounded, onPressed: () => _create(context, reload))),
          if (teacher) const SizedBox(height: 14),
          if (list.isEmpty)
            const EmptyState(Icons.assignment_outlined, 'No assignments yet.')
          else
            for (final a in list)
              Builder(builder: (context) {
                final due = a['dueAt'] == null ? null : DateTime.parse(a['dueAt']).toLocal();
                final overdue = due != null && due.isBefore(DateTime.now());
                final mine = a['mine'];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: AppCard(
                    title: a['title'],
                    description: due == null ? 'No deadline' : 'Due ${_when(a['dueAt'])}${overdue ? ' · closed for on-time hand-in' : ''}',
                    trailing: teacher
                        ? Row(mainAxisSize: MainAxisSize.min, children: [
                            AppBadge('${a['submissionCount']} handed in', tone: BadgeTone.info),
                            IconButton(
                                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                onPressed: () async {
                                  if (!await confirm(context, 'Delete assignment?', 'All hand-ins for it are deleted too.', ok: 'Delete', danger: true)) return;
                                  if (context.mounted) await guard(context, () => Api.I.delete('/api/class/assignments/${a['id']}'));
                                  reload();
                                }),
                          ])
                        : (mine != null ? AppBadge(mine['late'] == true ? 'Handed in late' : 'Handed in', tone: mine['late'] == true ? BadgeTone.warning : BadgeTone.success, dot: true) : AppBadge(overdue ? 'Missing' : 'To do', tone: overdue ? BadgeTone.danger : BadgeTone.neutral)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if ((a['description'] ?? '').toString().isNotEmpty) Text(a['description'], style: context.tt.bodyMedium),
                      if (mine != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Your file: ${mine['name']} · ${humanSize(mine['size'])} · ${_when(mine['submittedAt'])}', style: context.tt.bodySmall)),
                      const SizedBox(height: 12),
                      Wrap(spacing: 8, children: [
                        if (teacher) AppButton('View hand-ins', icon: Icons.inbox_outlined, variant: BtnVariant.outline, compact: true, onPressed: () => _showSubmissions(context, a)),
                        if (!teacher) AppButton(mine == null ? 'Hand in a file' : 'Replace hand-in', icon: Icons.upload_rounded, compact: true, onPressed: () => _submit(context, a, reload)),
                      ]),
                    ]),
                  ),
                );
              }),
        ]),
      );
}

// ----------------------------------------------------------------- timetable

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

class TimetableTab extends StatelessWidget {
  final bool teacher;
  const TimetableTab({super.key, required this.teacher});

  Future<void> _add(BuildContext context, Future<void> Function() reload) async {
    final title = TextEditingController(), room = TextEditingController(), start = TextEditingController(text: '09:00'), end = TextEditingController(text: '10:30'), date = TextEditingController(), notes = TextEditingController();
    int day = 1;
    bool exam = false;
    final ok = await showAppDialog<bool>(context,
        title: 'Add to timetable',
        body: StatefulBuilder(builder: (c, set) => Column(children: [
              AppField('Title', controller: title, autofocus: true, hint: 'Networking lab'),
              const SizedBox(height: 10),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('This is an exam (one date)'), value: exam, onChanged: (v) => set(() => exam = v)),
              if (exam) AppField('Date (yyyy-MM-dd)', controller: date, hint: '2026-12-20') else DropdownButtonFormField<int>(initialValue: day, items: [for (var i = 0; i < 7; i++) DropdownMenuItem(value: i + 1, child: Text(_days[i]))], onChanged: (v) => set(() => day = v ?? 1)),
              const SizedBox(height: 10),
              Row(children: [Expanded(child: AppField('Starts (HH:mm)', controller: start)), const SizedBox(width: 10), Expanded(child: AppField('Ends (HH:mm)', controller: end))]),
              const SizedBox(height: 10),
              AppField('Room / lab', controller: room),
              const SizedBox(height: 10),
              AppField('Notes', controller: notes),
            ])),
        actions: [
          Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
          Builder(builder: (c) => AppButton('Add', onPressed: () => Navigator.pop(c, true))),
        ]);
    if (ok == true && context.mounted) {
      await guard(context, () => Api.I.post('/api/class/timetable', {'title': title.text, 'kind': exam ? 'EXAM' : 'CLASS', 'dayOfWeek': exam ? null : day, 'date': exam ? date.text : null, 'startTime': start.text, 'endTime': end.text, 'room': room.text, 'notes': notes.text}), success: 'Added');
      reload();
    }
  }

  @override
  Widget build(BuildContext context) => _Loader<List>(
        load: () async => await Api.I.get('/api/class/timetable') as List,
        builder: (context, list, reload) {
          final today = DateTime.now();
          final todayStr = '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
          final exams = list.where((e) => e['kind'] == 'EXAM' && (e['date'] ?? '').compareTo(todayStr) >= 0).toList()..sort((a, b) => '${a['date']}${a['startTime']}'.compareTo('${b['date']}${b['startTime']}'));
          Widget row(Map e) => AppRow(
                leading: IconTile(e['kind'] == 'EXAM' ? Icons.quiz_outlined : Icons.schedule_rounded),
                title: e['title'],
                subtitle: '${e['startTime']}${e['endTime'] != null ? ' - ${e['endTime']}' : ''}${(e['room'] ?? '').toString().isNotEmpty ? ' · ${e['room']}' : ''}${(e['notes'] ?? '').toString().isNotEmpty ? '\n${e['notes']}' : ''}',
                trailing: teacher
                    ? IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        onPressed: () async {
                          await guard(context, () => Api.I.delete('/api/class/timetable/${e['id']}'));
                          reload();
                        })
                    : null,
              );
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (teacher) Align(alignment: Alignment.centerLeft, child: AppButton('Add class or exam', icon: Icons.add_rounded, onPressed: () => _add(context, reload))),
            if (teacher) const SizedBox(height: 14),
            if (list.isEmpty) const EmptyState(Icons.calendar_month_outlined, 'The timetable is empty.'),
            if (exams.isNotEmpty) ...[
              const SectionTitle('Upcoming exams'),
              RowGroup(children: [
                for (final e in exams)
                  AppRow(
                    leading: const IconTile(Icons.quiz_outlined),
                    title: '${e['title']} · ${e['date']}',
                    subtitle: '${e['startTime']}${e['endTime'] != null ? ' - ${e['endTime']}' : ''}${(e['room'] ?? '').toString().isNotEmpty ? ' · ${e['room']}' : ''}',
                    trailing: teacher ? IconButton(icon: const Icon(Icons.delete_outline_rounded, size: 18), onPressed: () async { await guard(context, () => Api.I.delete('/api/class/timetable/${e['id']}')); reload(); }) : null,
                  ),
              ]),
              const SizedBox(height: 18),
            ],
            for (var d = 1; d <= 7; d++)
              Builder(builder: (context) {
                final items = list.where((e) => e['kind'] != 'EXAM' && e['dayOfWeek'] == d).toList()..sort((a, b) => '${a['startTime']}'.compareTo('${b['startTime']}'));
                if (items.isEmpty) return const SizedBox();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    SectionTitle(_days[d - 1] + (today.weekday == d ? '  · today' : '')),
                    RowGroup(children: [for (final e in items) row(e)]),
                  ]),
                );
              }),
          ]);
        },
      );
}

// ----------------------------------------------------------------- class files

class ClassFilesTab extends StatelessWidget {
  final bool teacher;
  const ClassFilesTab({super.key, required this.teacher});

  @override
  Widget build(BuildContext context) => _Loader<List>(
        load: () async => await Api.I.get('/api/class/files') as List,
        builder: (context, list, reload) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (teacher)
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton('Upload to class folder', icon: Icons.upload_file_rounded, onPressed: () async {
                final files = await pickFiles();
                for (final f in files) {
                  if (!context.mounted) return;
                  final bytes = await f.read(0, f.size);
                  if (!context.mounted) return;
                  await guard(context, () => Api.I.upload('/api/class/files', f.name, bytes), success: '${f.name} uploaded');
                  await f.close();
                }
                reload();
              }),
            ),
          if (teacher) const SizedBox(height: 14),
          if (list.isEmpty)
            const EmptyState(Icons.folder_open_rounded, 'Your teacher has not shared any class files yet. Notes, slides and starter code appear here.')
          else
            RowGroup(children: [
              for (final f in list)
                AppRow(
                  leading: const IconTile(Icons.insert_drive_file_outlined),
                  title: f['name'],
                  subtitle: '${humanSize(f['size'])} · ${f['uploader']} · ${_when(f['createdAt'])}',
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                        icon: const Icon(Icons.download_rounded),
                        onPressed: () async {
                          final b = await guard(context, () => Api.I.downloadBytes('/api/class/files/${f['id']}/download'));
                          if (b != null) await saveDownloadedFile(f['name'], b);
                        }),
                    if (teacher)
                      IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, size: 18),
                          onPressed: () async {
                            await guard(context, () => Api.I.delete('/api/class/files/${f['id']}'));
                            reload();
                          }),
                  ]),
                ),
            ]),
        ]),
      );
}

// ----------------------------------------------------------------- help

class HelpTab extends StatelessWidget {
  final bool teacher;
  const HelpTab({super.key, required this.teacher});

  @override
  Widget build(BuildContext context) => _Loader<List>(
        load: () async => await Api.I.get('/api/class/help') as List,
        builder: (context, list, reload) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (!teacher)
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton('Ask for help', icon: Icons.front_hand_outlined, onPressed: () async {
                final msg = TextEditingController(), place = TextEditingController();
                final ok = await showAppDialog<bool>(context,
                    title: 'Ask your teacher for help',
                    description: 'Your teacher sees this right away.',
                    body: Column(children: [
                      AppField('What do you need help with?', controller: msg, maxLines: 3, autofocus: true),
                      const SizedBox(height: 10),
                      AppField('Where are you? (lab / seat, optional)', controller: place),
                    ]),
                    actions: [
                      Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
                      Builder(builder: (c) => AppButton('Send', icon: Icons.send_rounded, onPressed: () => Navigator.pop(c, true))),
                    ]);
                if (ok == true && context.mounted) {
                  await guard(context, () => Api.I.post('/api/class/help', {'message': msg.text, 'place': place.text}), success: 'Your teacher has been told');
                  reload();
                }
              }),
            ),
          if (!teacher) const SizedBox(height: 14),
          if (list.isEmpty)
            EmptyState(Icons.front_hand_outlined, teacher ? 'No help requests. You are all caught up.' : 'You have no help requests.')
          else
            for (final h in list)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AppCard(
                  title: teacher ? '${h['student']}${(h['place'] ?? '').toString().isNotEmpty ? ' · ${h['place']}' : ''}' : h['message'],
                  description: _when(h['createdAt']),
                  trailing: AppBadge(h['status'] == 'DONE' ? 'Resolved' : 'Open', tone: h['status'] == 'DONE' ? BadgeTone.success : BadgeTone.warning, dot: true),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (teacher) Text(h['message'], style: context.tt.bodyMedium),
                    if ((h['reply'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Reply from ${h['handledBy']}: ${h['reply']}', style: context.tt.bodySmall)),
                    if (teacher && h['status'] != 'DONE') ...[
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, children: [
                        AppButton('Reply and resolve', icon: Icons.check_rounded, compact: true, onPressed: () async {
                          final reply = await prompt(context, 'Reply to ${h['student']}', label: 'Message (optional)', maxLines: 3);
                          if (reply == null || !context.mounted) return;
                          await guard(context, () => Api.I.put('/api/class/help/${h['id']}', {'status': 'DONE', 'reply': reply}));
                          reload();
                        }),
                      ]),
                    ],
                  ]),
                ),
              ),
        ]),
      );
}
