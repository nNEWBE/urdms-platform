import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'device_page.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Labs / rooms: create, rename, resize and delete labs, and place PCs on seats.
/// Admins drag a PC onto a seat (mouse, or long-press on touch) or tap a seat to pick a PC from a list.
/// Operators and viewers see the same plan read-only.
class LabsPage extends StatefulWidget {
  const LabsPage({super.key});

  @override
  State<LabsPage> createState() => _LabsPageState();
}

class _LabsPageState extends State<LabsPage> {
  int? _labId; // null = first lab
  bool _busy = false;

  bool get _edit => Api.I.isAdmin;

  @override
  void initState() {
    super.initState();
    Live.I.loadLabs();
  }

  Map<String, dynamic>? _current(List<Map<String, dynamic>> labs) {
    if (labs.isEmpty) return null;
    return labs.firstWhere((l) => l['id'] == _labId, orElse: () => labs.first);
  }

  Future<void> _assign(Map<String, dynamic> lab, int deviceId, int? row, int? col) async {
    setState(() => _busy = true);
    await guard(context, () => Api.I.post('/api/labs/${lab['id']}/assign', {'deviceId': deviceId, 'row': row, 'col': col}));
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _labDialog([Map<String, dynamic>? lab]) async {
    final name = TextEditingController(text: lab?['name']?.toString() ?? '');
    var rows = (lab?['rows'] ?? 4) as int;
    var seats = (lab?['seats'] ?? 6) as int;
    final ok = await showAppDialog<bool>(
      context,
      title: lab == null ? 'New lab' : 'Edit lab',
      description: 'A lab is a room with a grid of seats: rows from the front, seats along each row.',
      body: StatefulBuilder(builder: (c, set) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppField('Name', controller: name, autofocus: true, hint: 'e.g. Computer Lab A'),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: _Stepper('Rows', rows, (v) => set(() => rows = v))),
            const SizedBox(width: 12),
            Expanded(child: _Stepper('Seats per row', seats, (v) => set(() => seats = v))),
          ]),
          const SizedBox(height: 14),
          Center(child: _LayoutPreview(rows: rows, seats: seats)),
        ]);
      }),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton(lab == null ? 'Create lab' : 'Save', onPressed: () => Navigator.pop(c, true))),
      ],
    );
    if (ok != true || !mounted) return;
    final body = {'name': name.text.trim(), 'rows': rows, 'seats': seats};
    try {
      if (lab == null) {
        final r = await Api.I.post('/api/labs', body);
        setState(() => _labId = r['id'] as int);
      } else {
        try {
          await Api.I.put('/api/labs/${lab['id']}', body);
        } on ApiException catch (e) {
          if (e.status != 409 || !e.message.contains('seats that would no longer exist') || !mounted) rethrow;
          if (!await confirm(context, 'Shrink the layout?', e.message, ok: 'Move them out', danger: true)) return;
          await Api.I.put('/api/labs/${lab['id']}', {...body, 'force': true});
        }
      }
      await Live.I.loadLabs();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message, error: true);
    }
  }

  Future<void> _delete(Map<String, dynamic> lab) async {
    final n = lab['devices'];
    if (!await confirm(context, 'Delete ${lab['name']}?',
        '$n PC${n == 1 ? '' : 's'} in this lab will stay paired but lose their lab and seat. This cannot be undone.',
        ok: 'Delete lab', danger: true)) {
      return;
    }
    if (!mounted) return;
    await guard(context, () => Api.I.delete('/api/labs/${lab['id']}'), success: 'Lab deleted');
    setState(() => _labId = null);
    await Live.I.loadLabs();
  }

  /// Phone-friendly alternative to dragging: pick which PC sits on a seat.
  Future<void> _pickForSeat(Map<String, dynamic> lab, int row, int col, Map<String, dynamic>? current) async {
    final all = Live.I.sortedDevices;
    final q = TextEditingController();
    await showAppDialog<void>(
      context,
      title: 'Row $row, seat $col',
      description: current == null ? 'Choose a PC for this seat.' : 'Now: ${deviceLabel(current)}',
      width: 480,
      body: StatefulBuilder(builder: (c, set) {
        final needle = q.text.toLowerCase();
        final list = all.where((d) => d['id'] != current?['id'] && '${d['name']} ${d['hostname']} ${d['lab']}'.toLowerCase().contains(needle)).toList()
          ..sort((a, b) {
            int rank(Map x) => x['lab'] == null ? 0 : (x['lab'] == lab['name'] && x['seatRow'] == null ? 1 : 2);
            return rank(a).compareTo(rank(b));
          });
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: q,
            onChanged: (_) => set(() {}),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search PCs'),
          ),
          const SizedBox(height: 10),
          if (current != null) ...[
            AppButton('Take ${current['name']} off this seat',
                icon: Icons.event_seat_outlined,
                variant: BtnVariant.outline,
                onPressed: () {
                  Navigator.pop(c);
                  _assign(lab, current['id'] as int, null, null);
                }),
            const SizedBox(height: 10),
          ],
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: list.isEmpty
                ? const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('No PCs match.')))
                : ListView(shrinkWrap: true, children: [
                    for (final d in list)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: StatusDot(d['online'] == true),
                        title: Text(d['name']?.toString() ?? d['hostname']?.toString() ?? '#${d['id']}'),
                        subtitle: Text(d['lab'] == null
                            ? 'Not in a lab'
                            : '${d['lab']}${d['seatRow'] != null ? ' · R${d['seatRow']}-S${d['seatCol']}' : ' · no seat'}'),
                        onTap: () {
                          Navigator.pop(c);
                          _assign(lab, d['id'] as int, row, col);
                        },
                      ),
                  ]),
          ),
        ]);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final labs = Live.I.labs;
        final lab = _current(labs);
        final devices = Live.I.sortedDevices;
        final narrow = MediaQuery.sizeOf(context).width < 700;

        return ListView(padding: pagePadding(context), children: [
          PageHeader(
            'Labs',
            subtitle: labs.isEmpty ? 'No labs yet' : '${labs.length} lab${labs.length == 1 ? '' : 's'} · ${devices.length} PCs',
            actions: [if (_edit) AppButton('New lab', icon: Icons.add_rounded, compact: narrow, onPressed: () => _labDialog())],
          ),
          if (labs.isEmpty)
            EmptyState(Icons.meeting_room_outlined,
                _edit ? 'Create your first lab, then drag PCs onto its seats.' : 'No labs have been set up yet.',
                actionLabel: _edit ? 'New lab' : null, onAction: () => _labDialog())
          else ...[
            _LabTabs(labs: labs, selected: lab!['id'] as int, onSelect: (id) => setState(() => _labId = id)),
            const SizedBox(height: 16),
            _LabBoard(
              lab: lab,
              devices: devices,
              edit: _edit,
              busy: _busy,
              onAssign: (id, r, c) => _assign(lab, id, r, c),
              onPick: (r, c, cur) => _pickForSeat(lab, r, c, cur),
              onEdit: () => _labDialog(lab),
              onDelete: () => _delete(lab),
            ),
            const SizedBox(height: 16),
            _UnassignedTray(devices: devices.where((d) => d['lab'] == null || (d['lab'] as String).isEmpty).toList(), edit: _edit),
          ],
        ]);
      },
    );
  }
}

class _Stepper extends StatelessWidget {
  final String label;
  final int value;
  final ValueChanged<int> onChanged;
  const _Stepper(this.label, this.value, this.onChanged);

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: context.tt.labelMedium?.copyWith(color: context.cs.onSurface)),
      const SizedBox(height: 6),
      Container(
        height: 44,
        decoration: BoxDecoration(border: Border.all(color: context.line), borderRadius: BorderRadius.circular(Radii.md)),
        child: Row(children: [
          IconButton(icon: const Icon(Icons.remove_rounded, size: 18), onPressed: value > 1 ? () => onChanged(value - 1) : null),
          Expanded(child: Center(child: Text('$value', style: context.tt.titleMedium))),
          IconButton(icon: const Icon(Icons.add_rounded, size: 18), onPressed: value < 30 ? () => onChanged(value + 1) : null),
        ]),
      ),
    ]);
  }
}

class _LayoutPreview extends StatelessWidget {
  final int rows, seats;
  const _LayoutPreview({required this.rows, required this.seats});

  @override
  Widget build(BuildContext context) {
    final cell = (220 / seats).clamp(5.0, 16.0);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Container(width: seats * (cell + 3), height: 3, margin: const EdgeInsets.only(bottom: 6), color: context.line),
      for (var r = 0; r < rows.clamp(1, 12); r++)
        Row(mainAxisSize: MainAxisSize.min, children: [
          for (var s = 0; s < seats; s++)
            Container(
              width: cell,
              height: cell * 0.7,
              margin: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(color: context.pal.accent.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2)),
            ),
        ]),
      const SizedBox(height: 6),
      Text('$rows × $seats = ${rows * seats} seats', style: context.tt.bodySmall),
    ]);
  }
}

class _LabTabs extends StatelessWidget {
  final List<Map<String, dynamic>> labs;
  final int selected;
  final ValueChanged<int> onSelect;
  const _LabTabs({required this.labs, required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final l in labs)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _LabChip(lab: l, selected: l['id'] == selected, onTap: () => onSelect(l['id'] as int)),
          ),
      ]),
    );
  }
}

class _LabChip extends StatelessWidget {
  final Map<String, dynamic> lab;
  final bool selected;
  final VoidCallback onTap;
  const _LabChip({required this.lab, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.lg),
      onTap: onTap,
      child: AnimatedContainer(
        duration: kFast,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? cs.surfaceContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: selected ? cs.onSurface.withValues(alpha: 0.5) : context.line),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(lab['name'].toString(), style: context.tt.titleSmall),
          const SizedBox(height: 2),
          Text('${lab['online']}/${lab['devices']} online · ${lab['rows']}×${lab['seats']}', style: context.tt.bodySmall),
        ]),
      ),
    );
  }
}

class _LabBoard extends StatelessWidget {
  final Map<String, dynamic> lab;
  final List<Map<String, dynamic>> devices;
  final bool edit, busy;
  final void Function(int deviceId, int? row, int? col) onAssign;
  final void Function(int row, int col, Map<String, dynamic>? current) onPick;
  final VoidCallback onEdit, onDelete;
  const _LabBoard({
    required this.lab,
    required this.devices,
    required this.edit,
    required this.busy,
    required this.onAssign,
    required this.onPick,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final rows = lab['rows'] as int, seats = lab['seats'] as int;
    final mine = devices.where((d) => (d['lab'] ?? '').toString().toLowerCase() == lab['name'].toString().toLowerCase()).toList();
    final at = <String, Map<String, dynamic>>{};
    final unseated = <Map<String, dynamic>>[];
    for (final d in mine) {
      if (d['seatRow'] != null && d['seatCol'] != null) {
        at['${d['seatRow']}-${d['seatCol']}'] = d;
      } else {
        unseated.add(d);
      }
    }
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final cellW = narrow ? 118.0 : 148.0, cellH = narrow ? 64.0 : 70.0;

    return AppCard(
      title: lab['name'].toString(),
      description: '$rows rows × $seats seats · ${mine.length} PC${mine.length == 1 ? '' : 's'}${edit && !narrow ? ' · drag a PC onto a seat, or tap a seat' : ''}',
      trailing: edit
          ? Row(mainAxisSize: MainAxisSize.min, children: [
              AppButton('Edit', icon: Icons.tune_rounded, variant: BtnVariant.outline, compact: true, onPressed: onEdit),
              const SizedBox(width: 6),
              IconButton(tooltip: 'Delete lab', icon: Icon(Icons.delete_outline_rounded, color: context.pal.danger), onPressed: onDelete),
            ])
          : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              margin: EdgeInsets.only(left: 32, bottom: 10),
              width: seats * (cellW + 8) - 8,
              padding: const EdgeInsets.only(bottom: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.line, width: 2))),
              child: Text('Front of room', style: context.tt.bodySmall),
            ),
            for (var r = 1; r <= rows; r++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  SizedBox(width: 32, child: Text('R$r', style: context.mono(size: 11.5, color: context.cs.outline))),
                  for (var s = 1; s <= seats; s++)
                    Padding(
                      padding: EdgeInsets.only(right: s == seats ? 0 : 8),
                      child: _Seat(
                        row: r,
                        col: s,
                        w: cellW,
                        h: cellH,
                        device: at['$r-$s'],
                        edit: edit,
                        onDrop: (id) => onAssign(id, r, s),
                        onTap: () {
                          final d = at['$r-$s'];
                          if (edit) {
                            onPick(r, s, d);
                          } else if (d != null) {
                            Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: d['id'] as int)));
                          }
                        },
                      ),
                    ),
                ]),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        // The lab's own tray: PCs in this lab with no seat yet. Dropping a PC here takes it off its seat.
        DragTarget<int>(
          onWillAcceptWithDetails: (_) => edit,
          onAcceptWithDetails: (d) => onAssign(d.data, null, null),
          builder: (context, cand, _) => AnimatedContainer(
            duration: kFast,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.md),
              color: cand.isNotEmpty ? context.pal.accent.withValues(alpha: 0.08) : context.cs.surfaceContainer.withValues(alpha: 0.5),
              border: Border.all(color: cand.isNotEmpty ? context.pal.accent : context.line),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(unseated.isEmpty ? 'Every PC in this lab has a seat' : 'In this lab, not on a seat (${unseated.length})',
                  style: context.tt.labelLarge),
              if (unseated.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [for (final d in unseated) _PcChip(d: d, edit: edit)]),
              ],
            ]),
          ),
        ),
      ]),
    );
  }
}

class _Seat extends StatelessWidget {
  final int row, col;
  final double w, h;
  final Map<String, dynamic>? device;
  final bool edit;
  final ValueChanged<int> onDrop;
  final VoidCallback onTap;
  const _Seat({required this.row, required this.col, required this.w, required this.h, required this.device, required this.edit, required this.onDrop, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return DragTarget<int>(
      onWillAcceptWithDetails: (d) => edit && d.data != device?['id'],
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, cand, _) {
        final hot = cand.isNotEmpty;
        final box = AnimatedContainer(
          duration: kFast,
          width: w,
          height: h,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.md),
            color: hot
                ? context.pal.accent.withValues(alpha: 0.12)
                : (device == null ? Colors.transparent : context.cs.surfaceContainer),
            border: Border.all(
              color: hot ? context.pal.accent : context.line,
              width: hot ? 1.6 : 1,
              strokeAlign: BorderSide.strokeAlignInside,
            ),
          ),
          child: device == null
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(edit ? Icons.add_rounded : Icons.event_seat_outlined, size: 16, color: context.cs.outline.withValues(alpha: 0.6)),
                    Text('S$col', style: context.mono(size: 10.5, color: context.cs.outline.withValues(alpha: 0.7))),
                  ]),
                )
              : _SeatContent(d: device!),
        );
        final tappable = InkWell(borderRadius: BorderRadius.circular(Radii.md), onTap: onTap, child: box);
        if (device == null || !edit) return tappable;
        return _drag(context, device!, tappable, w);
      },
    );
  }
}

Widget _drag(BuildContext context, Map<String, dynamic> d, Widget child, double w) {
  final feedback = Material(
    color: Colors.transparent,
    child: Container(
      width: w,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: context.cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: context.pal.accent),
        boxShadow: elevation(context.isDark, level: 2),
      ),
      child: Text(d['name']?.toString() ?? 'PC', style: context.tt.titleSmall, overflow: TextOverflow.ellipsis),
    ),
  );
  final ghost = Opacity(opacity: 0.35, child: child);
  // Mouse: drag at once. Touch: long-press, so scrolling the plan still works.
  final touch = MediaQuery.sizeOf(context).width < 900;
  return touch
      ? LongPressDraggable<int>(data: d['id'] as int, feedback: feedback, childWhenDragging: ghost, child: child)
      : Draggable<int>(data: d['id'] as int, feedback: feedback, childWhenDragging: ghost, child: child);
}

class _SeatContent extends StatelessWidget {
  final Map<String, dynamic> d;
  const _SeatContent({required this.d});

  @override
  Widget build(BuildContext context) {
    final online = d['online'] == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        Row(children: [
          Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: online ? context.pal.success : context.cs.outline)),
          const SizedBox(width: 6),
          Expanded(child: Text(d['name']?.toString() ?? 'PC', style: context.tt.labelLarge, overflow: TextOverflow.ellipsis)),
        ]),
        const SizedBox(height: 3),
        Text(
          d['ownerUsername'] != null ? '@${d['ownerUsername']}' : (online ? (d['foregroundApp'] ?? 'idle').toString() : 'offline'),
          style: context.tt.bodySmall,
          overflow: TextOverflow.ellipsis,
        ),
      ]),
    );
  }
}

class _PcChip extends StatelessWidget {
  final Map<String, dynamic> d;
  final bool edit;
  const _PcChip({required this.d, required this.edit});

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: context.cs.surface,
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: context.line),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: d['online'] == true ? context.pal.success : context.cs.outline)),
        const SizedBox(width: 8),
        Text(d['name']?.toString() ?? 'PC', style: context.tt.labelLarge),
        if (edit) ...[const SizedBox(width: 6), Icon(Icons.drag_indicator_rounded, size: 16, color: context.cs.outline)],
      ]),
    );
    final tap = InkWell(
      borderRadius: BorderRadius.circular(Radii.md),
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: d['id'] as int))),
      child: chip,
    );
    return edit ? _drag(context, d, tap, 160) : tap;
  }
}

class _UnassignedTray extends StatelessWidget {
  final List<Map<String, dynamic>> devices;
  final bool edit;
  const _UnassignedTray({required this.devices, required this.edit});

  @override
  Widget build(BuildContext context) {
    if (devices.isEmpty) return const SizedBox.shrink();
    return AppCard(
      title: 'Not in any lab (${devices.length})',
      description: edit ? 'Drag a PC onto a seat above to place it in that lab.' : 'These PCs have not been placed in a lab.',
      child: Wrap(spacing: 8, runSpacing: 8, children: [for (final d in devices) _PcChip(d: d, edit: edit)]),
    );
  }
}
