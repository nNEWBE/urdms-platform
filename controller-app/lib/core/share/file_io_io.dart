import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'file_types.dart';

/// Folder zipping needs plain file paths; Android's folder picker returns a content tree instead.
final bool canPickFolder = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
final bool isAndroidApp = Platform.isAndroid;
const _channel = MethodChannel('urdms/share');

/// Hashes a file in a background isolate so the UI never stalls and big files hash at full disk speed.
Future<String> _fileSha(String path) => Isolate.run(() async => (await sha256.bind(File(path).openRead()).first).toString());

class _MemSrc implements SrcFile {
  @override
  final String name;
  final Uint8List bytes;
  _MemSrc(this.name, this.bytes);
  @override
  int get size => bytes.length;
  @override
  String? get path => null;
  @override
  Future<Uint8List> read(int start, int len) async => Uint8List.sublistView(bytes, start, (start + len).clamp(0, bytes.length));
  @override
  Future<String?> quickSha256() => Isolate.run(() => sha256.convert(bytes).toString());
  @override
  Future<void> close() async {}
}

SrcFile memorySrc(String name, Uint8List bytes) => _MemSrc(name, bytes);

class _IoSrc implements SrcFile {
  @override
  final String path;
  @override
  final String name;
  @override
  final int size;
  final bool deleteAfter;
  RandomAccessFile? _raf;
  _IoSrc(this.path, this.name, this.size, {this.deleteAfter = false});

  @override
  Future<Uint8List> read(int start, int len) async {
    _raf ??= await File(path).open();
    await _raf!.setPosition(start);
    return _raf!.read(len);
  }

  @override
  Future<String?> quickSha256() => _fileSha(path);

  @override
  Future<void> close() async {
    await _raf?.close();
    _raf = null;
    if (deleteAfter) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
  }
}

Future<List<SrcFile>> pickFiles() async {
  final r = await FilePicker.pickFiles();
  final out = <SrcFile>[];
  for (final f in r) {
    var path = f.path;
    var temp = false;
    if (path == null) {
      // Content URI (Android): copy to the cache once so it can be read in pieces.
      final tmp = await getTemporaryDirectory();
      path = '${tmp.path}${Platform.pathSeparator}pick_${DateTime.now().microsecondsSinceEpoch}';
      final sink = File(path).openWrite();
      await sink.addStream(f.readAsByteStream());
      await sink.close();
      temp = true;
    }
    out.add(_IoSrc(path, cleanName(f.name), File(path).lengthSync(), deleteAfter: temp));
  }
  return out;
}

/// Picks a folder and zips it (in a background isolate) to a temp file that is deleted after sending.
Future<SrcFile?> pickFolderZipped() async {
  if (!canPickFolder) return null;
  final uri = await FilePicker.pickDirectory();
  if (uri == null) return null;
  final dir = uri.toFilePath();
  final tmp = await getTemporaryDirectory();
  final base = dir.split(RegExp(r'[\\/]')).where((e) => e.isNotEmpty).last;
  final out = '${tmp.path}${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}_$base.zip';
  await Isolate.run(() {
    final enc = ZipFileEncoder();
    enc.zipDirectory(Directory(dir), filename: out);
  });
  return _IoSrc(out, cleanName('$base.zip'), File(out).lengthSync(), deleteAfter: true);
}

class _IoDst implements DstFile {
  @override
  final String name;
  final String tmpPath;
  final String? finalDir;
  final RandomAccessFile raf;
  Future<void> _q = Future.value();
  _IoDst(this.name, this.tmpPath, this.finalDir, this.raf);

  @override
  Future<void> write(int offset, Uint8List data) {
    // One writer at a time: chunks arrive on several channels and must not interleave seek+write.
    final f = _q.then((_) async {
      await raf.setPosition(offset);
      await raf.writeFrom(data);
    });
    _q = f.catchError((_) {});
    return f;
  }

  @override
  Future<String> sha256Hex() async {
    await _q;
    await raf.flush();
    return _fileSha(tmpPath);
  }

  @override
  Future<String?> finish() async {
    await _q;
    await raf.close();
    if (Platform.isAndroid) {
      final uri = await _channel.invokeMethod<String>('saveToDownloads', {'path': tmpPath, 'name': name});
      try {
        await File(tmpPath).delete();
      } catch (_) {}
      return uri;
    }
    final dir = Directory(finalDir!);
    await dir.create(recursive: true);
    var dest = '${dir.path}${Platform.pathSeparator}$name';
    var n = 1;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    while (File(dest).existsSync()) {
      dest = '${dir.path}${Platform.pathSeparator}$stem ($n)$ext';
      n++;
    }
    try {
      await File(tmpPath).rename(dest);
    } on FileSystemException {
      await File(tmpPath).copy(dest);
      await File(tmpPath).delete();
    }
    return dest;
  }

  @override
  Future<void> abort() async {
    try {
      await raf.close();
      await File(tmpPath).delete();
    } catch (_) {}
  }
}

Future<DstFile> createDst(String name, int size) async {
  final clean = cleanName(name);
  final tmp = await getTemporaryDirectory();
  final rx = Directory('${tmp.path}${Platform.pathSeparator}urdms_rx');
  await rx.create(recursive: true);
  final path = '${rx.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}.part';
  final raf = await File(path).open(mode: FileMode.write);
  await raf.setPosition(size > 0 ? size - 1 : 0);
  if (size > 0) await raf.writeByte(0);
  String? dl;
  if (!Platform.isAndroid) {
    try {
      dl = (await getDownloadsDirectory())?.path;
    } catch (_) {}
    dl ??= tmp.path;
    dl = '$dl${Platform.pathSeparator}URDMS';
  }
  return _IoDst(clean, path, dl, raf);
}

/// Opens a received file or folder (Android content URI, or a path on desktop).
Future<void> openLocation(String location) async {
  if (Platform.isAndroid) {
    await _channel.invokeMethod('openFile', {'uri': location});
  } else if (Platform.isWindows) {
    await Process.run('explorer.exe', ['/select,', location]);
  }
}

final _incoming = StreamController<List<SrcFile>>.broadcast();
bool _bridgeReady = false;

Future<List<SrcFile>> _drainShared() async {
  final r = await _channel.invokeMethod<List<dynamic>>('takeShared');
  if (r == null) return [];
  return [
    for (final e in r)
      _IoSrc((e as Map)['path'] as String, cleanName(e['name'] as String), (e['size'] as num).toInt(), deleteAfter: true),
  ];
}

/// Files other apps shared into URDMS through Android's share sheet.
Stream<List<SrcFile>> get sharedIntoApp {
  if (!Platform.isAndroid) return const Stream.empty();
  if (!_bridgeReady) {
    _bridgeReady = true;
    _channel.setMethodCallHandler((c) async {
      if (c.method == 'onShared') {
        final l = await _drainShared();
        if (l.isNotEmpty) _incoming.add(l);
      }
    });
    Future.delayed(const Duration(milliseconds: 600), () async {
      final l = await _drainShared();
      if (l.isNotEmpty) _incoming.add(l);
    });
  }
  return _incoming.stream;
}

/// Android/desktop share sheet for files already on this device.
Future<void> shareOut(List<String> paths) async {
  await SharePlus.instance.share(ShareParams(files: [for (final p in paths) XFile(p)]));
}
