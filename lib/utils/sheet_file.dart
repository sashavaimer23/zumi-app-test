import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Таблица из файла → строки ячеек (первая строка — названия колонок).
/// Понимает Excel (.xlsx — первый лист) и текст: CSV / TSV (тогда вернёт null — текст разбирает импорт).
/// Возвращает null, если это не .xlsx.
List<List<String>>? readXlsx(Uint8List bytes) {
  final Archive arc;
  try {
    arc = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    return null;
  }
  String? text(String path) {
    final f = arc.findFile(path);
    if (f == null) return null;
    return utf8.decode(f.content as List<int>, allowMalformed: true);
  }

  // общие строки (Excel хранит тексты отдельно)
  final shared = <String>[];
  final ss = text('xl/sharedStrings.xml');
  if (ss != null) {
    for (final si in RegExp(r'<si>(.*?)</si>', dotAll: true).allMatches(ss)) {
      shared.add(_texts(si.group(1)!));
    }
  }

  // первый лист: workbook.xml → id → путь из workbook.xml.rels
  var sheetPath = 'xl/worksheets/sheet1.xml';
  final wb = text('xl/workbook.xml');
  final rels = text('xl/_rels/workbook.xml.rels');
  if (wb != null && rels != null) {
    final rid = RegExp(r'<sheet\b[^>]*?r:id="([^"]+)"').firstMatch(wb)?.group(1);
    if (rid != null) {
      for (final m in RegExp(r'<Relationship\b[^>]*>').allMatches(rels)) {
        final tag = m.group(0)!;
        if (RegExp('Id="${RegExp.escape(rid)}"').hasMatch(tag)) {
          final target = RegExp(r'Target="([^"]+)"').firstMatch(tag)?.group(1);
          if (target != null) {
            sheetPath = target.startsWith('/') ? target.substring(1) : 'xl/$target';
          }
        }
      }
    }
  }
  final sheet = text(sheetPath);
  if (sheet == null) return null;

  final out = <List<String>>[];
  for (final row in RegExp(r'<row\b[^>]*?(?:/>|>(.*?)</row>)', dotAll: true).allMatches(sheet)) {
    final body = row.group(1);
    if (body == null) continue;
    final cells = <int, String>{};
    var next = 0;
    for (final c in RegExp(r'<c\b([^>]*?)(?:/>|>(.*?)</c>)', dotAll: true).allMatches(body)) {
      final attrs = c.group(1) ?? '';
      final inner = c.group(2) ?? '';
      final ref = RegExp(r'\br="([A-Z]+)\d+"').firstMatch(attrs)?.group(1);
      final col = ref != null ? _colIndex(ref) : next;
      next = col + 1;
      final type = RegExp(r'\bt="([^"]+)"').firstMatch(attrs)?.group(1);
      final v = RegExp(r'<v>(.*?)</v>', dotAll: true).firstMatch(inner)?.group(1);
      String value;
      if (type == 's') {
        final i = int.tryParse(v ?? '');
        value = i != null && i < shared.length ? shared[i] : '';
      } else if (type == 'inlineStr') {
        value = _texts(inner);
      } else {
        value = _unescape(v ?? '');
        if (type == null && value.endsWith('.0')) value = value.substring(0, value.length - 2);
      }
      cells[col] = value;
    }
    if (cells.values.every((x) => x.trim().isEmpty)) continue;
    final width = cells.keys.fold<int>(0, (a, b) => b + 1 > a ? b + 1 : a);
    out.add([for (var i = 0; i < width; i++) cells[i] ?? '']);
  }
  return out;
}

String _texts(String xml) => _unescape(
    RegExp(r'<t\b[^>]*>(.*?)</t>', dotAll: true).allMatches(xml).map((m) => m.group(1)!).join());

int _colIndex(String letters) {
  var n = 0;
  for (final ch in letters.codeUnits) {
    n = n * 26 + (ch - 64);
  }
  return n - 1;
}

String _unescape(String s) => s
    .replaceAll('_x000D_', '')
    .replaceAllMapped(RegExp(r'&#(x?)([0-9a-fA-F]+);'),
        (m) => String.fromCharCode(int.parse(m.group(2)!, radix: m.group(1)!.isEmpty ? 10 : 16)))
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');
