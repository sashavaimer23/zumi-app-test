import 'dart:typed_data';

import 'pick_file_stub.dart' if (dart.library.html) 'pick_file_web.dart' as impl;

/// Выбрать файл с устройства (сайт). Возвращает (имя, содержимое) или null.
/// [accept] — например '.xlsx,.csv'. В приложении (не сайт) — всегда null.
Future<(String, Uint8List)?> pickFile(String accept) => impl.pickFile(accept);
