import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/file_save.dart';
import '../core/live.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Remote file browser: folders first, natural name order, sort by name/size/date/type, hidden and system files,
/// per-entry access errors, drives with free space, and paging for very large folders (nothing is skipped silently).
class FilesTab extends StatefulWidget {
  final int deviceId;
  final bool online;
  const FilesTab({super.key, required this.deviceId, required this.online});

  @override
  State<FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends State<FilesTab> with AutomaticKeepAliveClientMixin {
  String _path = '';
  String? _parent;
  bool _loading = false;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>>? _entries;
  Map<String, dynamic> _meta = {};
  String _sort = 'name';
  bool _desc = false;
  bool _showHidden = true;
  String _filter = '';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (widget.online) _load('');
  }

  /// Loads a folder (or the next page of it when [more] is true).
  Future<void> _load(String path, {bool more = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final offset = more ? (_entries?.length ?? 0) : 0;
    final r = await guard(
        context,
        () => Api.I.command(widget.deviceId, 'list_files',
            {'path': path, 'sort': _sort, 'desc': _desc, 'offset': offset, 'limit': 2000, 'showHidden': _showHidden}, 60));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r == null) return;
      if (r['status'] != 'OK') {
        _error = '${r['output'] ?? 'Failed to list files'}';
        return;
      }
      final data = jsonDecode(r['output'] ?? '{}') as Map<String, dynamic>;
      _path = (data['path'] ?? '').toString();
      _parent = data['parent']?.toString();
      _meta = data;
      final page = (data['entries'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      _entries = more ? [...?_entries, ...page] : page;
    });
  }

  Future<void> _upload() async {
    if (_path.isEmpty) {
      toast(context, 'Open a folder first before uploading', error: true);
      return;
    }
    final picked = await FilePicker.pickFile(dialogTitle: 'Select file to upload');
    if (picked == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.length > 100 * 1024 * 1024) {
        toast(context, 'File exceeds 100 MB upload limit', error: true);
        return;
      }
      toast(context, 'Uploading ${picked.name}...');
      final r = await guard(context, () => Api.I.upload('/api/devices/${widget.deviceId}/files/upload', picked.name, bytes, {'dir': _path}));
      if (r != null && mounted) {
        final ok = r['status'] == 'OK';
        toast(context, ok ? 'Uploaded ${picked.name} to $_path' : '${r['output'] ?? 'Upload failed'}', error: !ok);
        if (ok) _load(_path);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mkdir() async {
    if (_path.isEmpty) {
      toast(context, 'Open a folder first before creating a subfolder', error: true);
      return;
    }
    final name = await prompt(context, 'Create folder', label: 'Folder name');
    if (name == null || name.trim().isEmpty || !mounted) return;
    final clean = name.trim();
    if (clean.contains('/') || clean.contains('\\') || clean == '..' || clean == '.') {
      toast(context, 'Invalid folder name', error: true);
      return;
    }
    final target = _path.endsWith('\\') ? '$_path$clean' : '$_path\\$clean';
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'mkdir', {'path': target}));
    if (r != null && mounted) {
      final ok = r['status'] == 'OK';
      toast(context, ok ? 'Created folder $clean' : '${r['output'] ?? 'Failed'}', error: !ok);
      if (ok) _load(_path);
    }
  }

  Future<void> _download(Map<String, dynamic> entry) async {
    final path = entry['path']?.toString() ?? '';
    final name = entry['name']?.toString() ?? 'download.bin';
    if (path.isEmpty) return;
    setState(() => _busy = true);
    try {
      toast(context, 'Fetching $name from device...');
      final transfer = await guard(context, () => Api.I.post('/api/devices/${widget.deviceId}/files/download', {'path': path}));
      if (transfer == null || !mounted) return;
      final tid = transfer['transferId']?.toString() ?? '';
      final dlName = transfer['name']?.toString() ?? name;
      final bytes = await guard(context, () => Api.I.downloadBytes('/api/files/transfers/$tid'));
      if (bytes == null || !mounted) return;
      final saved = await saveDownloadedFile(dlName, bytes);
      if (!mounted) return;
      toast(context, saved != null ? 'Saved $dlName' : 'Download cancelled');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Map<String, dynamic> entry) async {
    final name = entry['name']?.toString() ?? '';
    final isDir = entry['isDir'] == true;
    final ok = await confirm(context, 'Delete ${isDir ? 'folder' : 'file'}',
        'Permanently delete "$name" from this device?${isDir ? ' All files inside will be removed.' : ''}',
        danger: true, ok: 'Delete');
    if (!ok || !mounted) return;
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'delete_file', {'path': entry['path']}));
    if (r != null && mounted) {
      final success = r['status'] == 'OK';
      toast(context, success ? 'Deleted $name' : '${r['output'] ?? 'Delete failed'}', error: !success);
      if (success) _load(_path);
    }
  }

  Future<void> _openInExplorer(String path) async {
    final p = path.trim();
    if (p.isEmpty) return;
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'open_path', {'path': p}, 20));
    if (r != null && mounted) {
      final ok = r['status'] == 'OK';
      toast(context, ok ? 'Opened in Explorer on the PC' : '${r['output'] ?? 'Failed to open path'}', error: !ok);
    }
  }

  void _setSort(String s) {
    setState(() {
      if (_sort == s) {
        _desc = !_desc;
      } else {
        _sort = s;
        _desc = s == 'size' || s == 'date';
      }
    });
    _load(_path);
  }

  Widget _sortChip(String id, String label) => ChoiceChip(
        label: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label),
          if (_sort == id) Icon(_desc ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 14),
        ]),
        selected: _sort == id,
        onSelected: widget.online && !_loading ? (_) => _setSort(id) : null,
      );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final canOp = Api.I.isOperator;
    final isAdmin = Api.I.isAdmin;
    final all = _entries;
    final shown = all == null ? null : (_filter.isEmpty ? all : all.where((e) => '${e['name']}'.toLowerCase().contains(_filter)).toList());
    final total = (_meta['total'] as num?)?.toInt() ?? all?.length ?? 0;
    final hasMore = _meta['hasMore'] == true;
    final errors = (_meta['errors'] as num?)?.toInt() ?? 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
        child: AppCard(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              AppButton('Drives', icon: Icons.storage_rounded, variant: BtnVariant.secondary, compact: true, onPressed: widget.online && !_loading && !_busy ? () => _load('') : null),
              AppButton('Up', icon: Icons.arrow_upward_rounded, variant: BtnVariant.outline, compact: true, onPressed: widget.online && !_loading && !_busy && _parent != null ? () => _load(_parent!) : null),
              AppButton('Refresh', icon: Icons.refresh_rounded, variant: BtnVariant.outline, compact: true, busy: _loading, onPressed: widget.online && !_loading && !_busy ? () => _load(_path) : null),
              if (canOp) AppButton('Upload file', icon: Icons.upload_file_rounded, compact: true, onPressed: widget.online && !_busy && _path.isNotEmpty ? _upload : null),
              if (canOp) AppButton('New folder', icon: Icons.create_new_folder_outlined, variant: BtnVariant.outline, compact: true, onPressed: widget.online && !_busy && _path.isNotEmpty ? _mkdir : null),
              if (isAdmin) AppButton('Open in Explorer', icon: Icons.open_in_new_rounded, variant: BtnVariant.outline, compact: true, onPressed: widget.online && !_busy && _path.isNotEmpty ? () => _openInExplorer(_path) : null),
              SizedBox(
                width: 200,
                child: TextField(
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded, size: 18), hintText: 'Filter loaded names', isDense: true),
                  onChanged: (v) => setState(() => _filter = v.toLowerCase()),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              _sortChip('name', 'Name'),
              _sortChip('size', 'Size'),
              _sortChip('date', 'Date'),
              _sortChip('type', 'Type'),
              FilterChip(
                label: const Text('Hidden & system'),
                selected: _showHidden,
                onSelected: widget.online && !_loading
                    ? (v) {
                        setState(() => _showHidden = v);
                        _load(_path);
                      }
                    : null,
              ),
            ]),
            Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Divider(height: 1, color: context.line)),
            Row(children: [
              Icon(Icons.folder_open_rounded, size: 16, color: context.cs.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(child: SelectableText(_path.isEmpty ? 'Drives and quick folders' : _path, style: context.mono(size: 12))),
              if (_path.isNotEmpty && all != null)
                AppBadge('${_meta['dirs'] ?? 0} folders · ${_meta['files'] ?? 0} files${errors > 0 ? ' · $errors unreadable' : ''}'),
            ]),
          ]),
        ),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Container(
            decoration: BoxDecoration(
              color: context.cs.surface,
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(color: context.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: _error != null
                ? EmptyState(Icons.lock_outline_rounded, _error!, actionLabel: _parent != null && _parent!.isNotEmpty ? 'Go up' : null, onAction: () => _load(_parent ?? ''))
                : shown == null
                    ? EmptyState(Icons.folder_outlined, widget.online ? 'Press Drives or Refresh to browse files.' : 'Device is offline.')
                    : shown.isEmpty
                        ? const EmptyState(Icons.folder_open_outlined, 'Nothing to show here.')
                        : ListView.separated(
                            padding: EdgeInsets.zero,
                            itemCount: shown.length + (hasMore && _filter.isEmpty ? 1 : 0),
                            separatorBuilder: (_, _) => Divider(height: 1, color: context.line),
                            itemBuilder: (_, i) {
                              if (i == shown.length) {
                                return Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Center(
                                    child: AppButton('Load more (${all!.length} of $total)', variant: BtnVariant.outline, compact: true, busy: _loading, onPressed: () => _load(_path, more: true)),
                                  ),
                                );
                              }
                              final e = shown[i];
                              final isDir = e['isDir'] == true;
                              final isDrive = e['drive'] == true;
                              final size = (e['size'] as num?)?.toInt() ?? 0;
                              final free = (e['free'] as num?)?.toInt();
                              final mod = (e['modifiedAt'] as num?)?.toInt() ?? 0;
                              final err = e['error']?.toString();
                              final parts = <String>[
                                if (isDrive) '${fmtBytes(free)} free of ${fmtBytes(size)}' else if (!isDir) fmtBytes(size),
                                if (mod > 0) fmtTime(DateTime.fromMillisecondsSinceEpoch(mod).toIso8601String()),
                                if (e['hidden'] == true) 'hidden',
                                if (e['system'] == true) 'system',
                                if (e['readOnly'] == true) 'read-only',
                                if (e['link'] == true) 'link',
                                ?err,
                              ];
                              return ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                                leading: IconTile(
                                  isDrive ? Icons.storage_rounded : isDir ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
                                  color: err != null ? context.pal.danger : isDir ? context.pal.warning : context.cs.onSurfaceVariant,
                                  size: 32,
                                ),
                                title: Text('${e['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall?.copyWith(color: e['hidden'] == true ? context.cs.onSurfaceVariant : null)),
                                subtitle: parts.isEmpty ? null : Text(parts.join(' · '), style: context.tt.bodySmall?.copyWith(color: err != null ? context.pal.danger : null)),
                                onTap: isDir && widget.online && !_busy ? () => _load('${e['path']}') : null,
                                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                  if (isAdmin && '${e['path'] ?? ''}'.isNotEmpty)
                                    IconButton(
                                      tooltip: isDir ? 'Open folder in Explorer on the PC' : 'Select file in Explorer on the PC',
                                      icon: const Icon(Icons.open_in_new_rounded, size: 19),
                                      onPressed: widget.online && !_busy ? () => _openInExplorer('${e['path']}') : null,
                                    ),
                                  if (canOp && !isDrive && !isDir)
                                    IconButton(tooltip: 'Download', icon: const Icon(Icons.download_rounded, size: 20), onPressed: widget.online && !_busy ? () => _download(e) : null),
                                  if (canOp && !isDrive && _path.isNotEmpty)
                                    IconButton(
                                      tooltip: 'Delete',
                                      icon: Icon(Icons.delete_outline_rounded, size: 20, color: context.pal.danger),
                                      onPressed: widget.online && !_busy ? () => _delete(e) : null,
                                    ),
                                  if (!(canOp && !isDrive) && !isAdmin && isDir)
                                    Icon(Icons.chevron_right_rounded, size: 18, color: context.cs.onSurfaceVariant),
                                ]),
                              );
                            },
                          ),
          ),
        ),
      ),
    ]);
  }
}
