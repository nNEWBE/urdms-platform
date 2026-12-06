import 'dart:typed_data';

import 'package:http/http.dart' as http;

Future<Uint8List> readRecording(String pathOrBlobUrl) async => (await http.get(Uri.parse(pathOrBlobUrl))).bodyBytes;
