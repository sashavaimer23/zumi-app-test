// ignore: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;
import 'dart:async';
import 'dart:typed_data';

/// Сайт: обычное окно выбора файла браузера (на iPhone — «Файлы», на Mac — Finder)
Future<(String, Uint8List)?> pickFile(String accept) {
  final done = Completer<(String, Uint8List)?>();
  final input = html.FileUploadInputElement()..accept = accept;
  input.onChange.listen((_) {
    final files = input.files;
    if (files == null || files.isEmpty) {
      done.complete(null);
      return;
    }
    final f = files.first;
    final reader = html.FileReader();
    reader.onLoadEnd.listen((_) {
      final res = reader.result;
      if (res is ByteBuffer) {
        done.complete((f.name, res.asUint8List()));
      } else if (res is Uint8List) {
        done.complete((f.name, res));
      } else {
        done.complete(null);
      }
    });
    reader.readAsArrayBuffer(f);
  });
  input.click();
  return done.future;
}
