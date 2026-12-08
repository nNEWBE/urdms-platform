import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Student software requests: approve / reject / reply / install from catalog / complete.
class RequestsPage extends StatefulWidget {
  const RequestsPage({super.key});

  @override
  State<RequestsPage> createState() => _RequestsPageState();
}

class _RequestsPageState extends State<RequestsPage> {
  String _status = 'PENDING';
  String _q = '';
  List<dynamic> _items = [];
  bool _loading = true;
  StreamSubscription? _sub;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = Live.I.events.listen((m) {
      if (m['type'] == 'request_new' || m['type'] == 'request_update') _load();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final qs = <String>[
      if (_status != 'ALL') 'status=$_status',
      if (_q.isNotEmpty) 'q=${Uri.encodeQueryComponent(_q)}',
    ].join('&');
    final r = await guard(context, () => Api.I.get('/api/requests${qs.isEmpty ? '' : '?$qs'}'));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r != null) _items = r as List;
    });
  }

  Future<void> _update(Map r, String status, {bool askReply = false}) async {
    String? reply = r['reply'];
    if (askReply) {
      reply = await prompt(context, '${status[0]}${status.substring(1).toLowerCase()} request #${r['id']}',
          label: 'Reply to the student (optional)', initial: reply ?? '', maxLines: 3);
      if (reply == null) return;
    }
    if (!mounted) return;
    await guard(context, () => Api.I.put('/api/requests/${r['id']}', {'status': status, 'reply': reply}),
        success: 'Request #${r['id']} → $status');
    _load();
  }

  Future<void> _installFor(Map r) async {
    final catalog = await guard(context, () => Api.I.get('/api/catalog'));
    if (catalog == null || !mounted) return;
    final want = (r['software'] ?? '').toString().toLowerCase();
    final list = List<Map>.from(catalog as List)
      ..sort((a, b) {
        final ma = a['name'].toString().toLowerCase().contains(want) || want.contains(a['name'].toString().toLowerCase().split(' ').first);
        final mb = b['name'].toString().toLowerCase().contains(want) || want.contains(b['name'].toString().toLowerCase().split(' ').first);
        return ma == mb ? 0 : (ma ? -1 : 1);
      });
    final item = await showAppDialog<Map>(
      context,
      title: 'Install for ${r['deviceName']}',
      description: 'Pick a package from the approved catalog.',
      body: Builder(
        builder: (c) => RowGroup(children: [
          for (final i in list) AppRow(title: i['name'], subtitle: i['wingetId'], onTap: () => Navigator.pop(c, i)),
        ]),
      ),
    );
    if (item == null || !mounted) return;
    await guard(context, () => Api.I.put('/api/requests/${r['id']}',
        {'status': 'APPROVED', 'reply': 'Approved. Installing ${item['name']} now.'}));
    if (!mounted) return;
    toast(context, 'Installing ${item['name']} on ${r['deviceName']}...');
    final res = await guard(context, () => Api.I.command(r['deviceId'], 'install_app', {'catalogId': item['id']}, 120));
    if (res == null || !mounted) return;
    if (res['status'] == 'OK') {
      await guard(context, () => Api.I.put('/api/requests/${r['id']}',
          {'status': 'COMPLETED', 'reply': '${item['name']} has been installed on your PC.'}), success: 'Installed and completed');
    } else {
      toast(context, 'Install ${res['status']}: ${res['output'] ?? 'still running'}', error: res['status'] == 'FAILED');
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final pad = pagePadding(context);
    return Column(children: [
      Padding(
        padding: EdgeInsets.fromLTRB(pad.left, pad.top, pad.right, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PageHeader('Requests', subtitle: _items.isEmpty ? 'Student software requests' : '${_items.length} shown'),
          Wrap(spacing: 8, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
          for (final s in ['PENDING', 'APPROVED', 'REJECTED', 'COMPLETED', 'ALL']) ...[
            ChoiceChip(
              label: Text(s[0] + s.substring(1).toLowerCase()),
              selected: _status == s,
              onSelected: (_) {
                setState(() => _status = s);
                _load();
              },
            ),
            const SizedBox(width: 6),
          ],
            ]),
          ),
          SizedBox(
            width: MediaQuery.sizeOf(context).width < 700 ? double.infinity : 260,
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'PC ID / name, software, student'),
              onChanged: (v) {
                _q = v.trim();
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 350), _load);
              },
            ),
          ),
          ]),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _items.isEmpty
                ? const EmptyState(Icons.inbox_rounded, 'No requests here.\nStudents send requests from the agent tray icon.')
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView.builder(
                      padding: EdgeInsets.fromLTRB(pad.left, 0, pad.right, 24),
                      itemCount: _items.length,
                      itemBuilder: (_, i) {
                        final r = _items[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: AppCard(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Row(children: [
                                Text('#${r['id']}', style: context.mono(size: 12.5, color: context.cs.onSurfaceVariant)),
                                const SizedBox(width: 10),
                                Expanded(child: Text('${r['software']}', style: context.tt.titleMedium)),
                                StatusChip(r['status']),
                              ]),
                              const SizedBox(height: 8),
                              Text('${r['requestType']}, student ${r['studentId']}, ${r['deviceName']} (ID ${r['deviceId']}, ${r['deviceIp'] ?? '-'})', style: context.tt.bodyMedium),
                              const SizedBox(height: 2),
                              Text(fmtTime(r['createdAt']), style: context.tt.bodySmall),
                              if ((r['reason'] ?? '').toString().isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text('Reason: ${r['reason']}', style: context.tt.bodyMedium),
                              ],
                              if ((r['reply'] ?? '').toString().isNotEmpty)
                                Container(
                                  margin: const EdgeInsets.only(top: 10),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(color: context.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.md)),
                                  child: Text('Reply from ${r['handledBy'] ?? 'staff'}: ${r['reply']}', style: context.tt.bodySmall?.copyWith(color: context.cs.onSurface)),
                                ),
                              if (Api.I.isOperator) ...[
                                const SizedBox(height: 14),
                                Wrap(spacing: 8, runSpacing: 8, children: [
                                  if (r['status'] == 'PENDING') ...[
                                    AppButton('Approve', icon: Icons.check, compact: true, onPressed: () => _update(r, 'APPROVED', askReply: true)),
                                    AppButton('Reject', icon: Icons.close, compact: true, variant: BtnVariant.outline, onPressed: () => _update(r, 'REJECTED', askReply: true)),
                                  ],
                                  if (Api.I.isAdmin && (r['status'] == 'PENDING' || r['status'] == 'APPROVED'))
                                    AppButton('Install now', icon: Icons.download, compact: true, variant: BtnVariant.secondary, onPressed: () => _installFor(r)),
                                  if (r['status'] == 'APPROVED')
                                    AppButton('Mark completed', icon: Icons.done_all, compact: true, variant: BtnVariant.outline, onPressed: () => _update(r, 'COMPLETED', askReply: true)),
                                  AppButton('Reply', icon: Icons.reply, compact: true, variant: BtnVariant.ghost, onPressed: () => _update(r, r['status'], askReply: true)),
                                ]),
                              ],
                            ]),
                          ),
                        );
                      },
                    ),
                  ),
      ),
    ]);
  }
}
