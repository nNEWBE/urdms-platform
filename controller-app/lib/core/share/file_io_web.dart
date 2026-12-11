import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:web/web.dart' as web;

import 'file_types.dart';

const bool canPickFolder = false;
const bool isAndroidApp = false;

class _WebSrc implements SrcFile {
  @override
  final String name;
  final Uint8List bytes;
  _WebSrc(this.name, this.bytes);
  @override
  int get size => bytes.length;
  @override
  String? get path => null;
  @override
  Future<Uint8List> read(int start, int len) async => Uint8List.sublistView(bytes, start, (start + len).clamp(0, bytes.length));
  @override
  Future<String?> quickSha256() => _subtleSha256(bytes);
  @override
  Future<void> close() async {}
}

/// The browser's own SHA-256 (WebCrypto): about 50 times faster than hashing in Dart.
Future<String> _subtleSha256(Uint8List data) async {
  final out = await web.window.crypto.subtle.digest('SHA-256'.toJS, data.toJS).toDart;
  final b = (out as JSArrayBuffer).toDart.asUint8List();
  return [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
}

SrcFile memorySrc(String name, Uint8List bytes) => _WebSrc(name, bytes);

Future<List<SrcFile>> pickFiles() async {
  final r = await FilePicker.pickFiles();
  return [for (final f in r) _WebSrc(cleanName(f.name), await f.readAsBytes())];
}

Future<SrcFile?> pickFolderZipped() async => null;

class _WebDst implements DstFile {
  @override
  final String name;
  final Uint8List buf;
  _WebDst(this.name, int size) : buf = Uint8List(size);

  @override
  Future<void> write(int offset, Uint8List data) async => buf.setRange(offset, offset + data.length, data);

  @override
  Future<String> sha256Hex() => _subtleSha256(buf);

  @override
  Future<String?> finish() async {
    final blob = web.Blob([buf.toJS].toJS);
    final url = web.URL.createObjectURL(blob);
    final a = web.document.createElement('a') as web.HTMLAnchorElement
      ..href = url
      ..download = name;
    web.document.body!.append(a);
    a.click();
    a.remove();
    Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
    return 'Browser downloads';
  }

  @override
  Future<void> abort() async {}
}

Future<DstFile> createDst(String name, int size) async => _WebDst(cleanName(name), size);

Future<void> openLocation(String location) async {}

/// Only the Android app receives files from other apps' share sheet.
Stream<List<SrcFile>> get sharedIntoApp => const Stream.empty();

Future<void> shareOut(List<String> paths) async {}
