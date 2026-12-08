import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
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
    final item = await showDialog<Map>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('Install for ${r['deviceName']}'),
        children: [
          for (final i in list)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, i),
              child: ListTile(title: Text(i['name']), subtitle: Text(i['wingetId'])),
            ),
        ],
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
          for (final s in ['PENDING', 'APPROVED', 'REJECTED', 'COMPLETED', 'ALL'])
            ChoiceChip(
              label: Text(s[0] + s.substring(1).toLowerCase()),
              selected: _status == s,
              onSelected: (_) {
                setState(() => _status = s);
                _load();
              },
            ),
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
                        return FadeSlideIn(delay: FadeSlideIn.stagger(i, stepMs: 35), child: Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Row(children: [
                                Container(
                                  margin: const EdgeInsets.only(right: 10),
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(color: context.cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
                                  child: Text('#${r['id']}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                                ),
                                Expanded(child: Text('${r['software']}', style: Theme.of(context).textTheme.titleMedium)),
                                StatusChip(r['status']),
                              ]),
                              const SizedBox(height: 6),
                              Text('${r['requestType']} · student ${r['studentId']} · ${r['deviceName']} (ID ${r['deviceId']}, ${r['deviceIp'] ?? '-'})'),
                              Text(fmtTime(r['createdAt']), style: Theme.of(context).textTheme.bodySmall),
                              const SizedBox(height: 6),
                              Text('Reason: ${r['reason']}'),
                              if ((r['reply'] ?? '').toString().isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text('Reply (${r['handledBy'] ?? ''}): ${r['reply']}',
                                      style: TextStyle(color: Theme.of(context).colorScheme.primary)),
                                ),
                              if (Api.I.isOperator) ...[
                                const SizedBox(height: 8),
                                Wrap(spacing: 8, runSpacing: 6, children: [
                                  if (r['status'] == 'PENDING') ...[
                                    FilledButton.icon(onPressed: () => _update(r, 'APPROVED', askReply: true), icon: const Icon(Icons.check), label: const Text('Approve')),
                                    OutlinedButton.icon(onPressed: () => _update(r, 'REJECTED', askReply: true), icon: const Icon(Icons.close), label: const Text('Reject')),
                                  ],
                                  if (Api.I.isAdmin && (r['status'] == 'PENDING' || r['status'] == 'APPROVED'))
                                    FilledButton.tonalIcon(onPressed: () => _installFor(r), icon: const Icon(Icons.download), label: const Text('Install now')),
                                  if (r['status'] == 'APPROVED')
                                    OutlinedButton.icon(onPressed: () => _update(r, 'COMPLETED', askReply: true), icon: const Icon(Icons.done_all), label: const Text('Mark completed')),
                                  TextButton.icon(onPressed: () => _update(r, r['status'], askReply: true), icon: const Icon(Icons.reply), label: const Text('Reply')),
                                ]),
                              ],
                            ]),
                          ),
                        ));
                      },
                    ),
                  ),
      ),
    ]);
  }
}
