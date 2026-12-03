part of 'admin_screen.dart';

// ======================================================================
// Команда готовит объявления за агента (044) и «забрать профиль» (045).
// Команда НЕ входит в аккаунт агента: объявления лежат в его аккаунте черновиками
// («Prepared by Zumi team»), публикует он сам.
// ======================================================================

/// Кнопки на карточке агента: «Add listing for agent» и «Import a table»
class _DraftActions extends StatelessWidget {
  const _DraftActions({required this.target, this.onDone});
  final DraftTarget target;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    return Wrap(spacing: 8, runSpacing: 6, children: [
      TextButton.icon(
        onPressed: () async {
          final ok = await Navigator.push<bool>(
              context, MaterialPageRoute(builder: (_) => PostWizard(forAgent: target)));
          if (ok == true) onDone?.call();
        },
        icon: const Icon(ZI.plus, size: 18, color: Zc.green),
        label: const Text('Add listing for agent', style: TextStyle(color: Zc.green)),
      ),
      TextButton.icon(
        onPressed: () async {
          final ok = await showModalBottomSheet<bool>(
            context: context,
            isScrollControlled: true,
            backgroundColor: Zc.bg,
            builder: (_) => _ImportSheet(target: target),
          );
          if (ok == true) onDone?.call();
        },
        icon: const Icon(ZI.fileText, size: 18, color: Zc.green),
        label: const Text('Import a table', style: TextStyle(color: Zc.green)),
      ),
    ]);
  }
}

/// Импорт многих объявлений: вставить таблицу (из Google Sheets / Excel — копировать и вставить) или CSV.
class _ImportSheet extends StatefulWidget {
  const _ImportSheet({required this.target});
  final DraftTarget target;

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  static const _template =
      'title\tdeal_type\tproperty_type\tprice\tcurrency\tbedrooms\tbathrooms\tarea\taddress\tdescription\n'
      '3 bedroom house with garden\trent\thouse\t15000\tZMW\t3\t2\tKabulonga\t12 Lukasu Rd\tBorehole, solar, wall fence';
  final _text = TextEditingController();
  List<Map<String, dynamic>> _rows = const [];
  String? _parseError;
  List<ImportRowResult>? _result;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  // названия колонок → поля сервера
  static const _alias = {
    'deal': 'deal_type', 'for': 'deal_type', 'type': 'property_type', 'kind': 'property_type',
    'beds': 'bedrooms', 'bedroom': 'bedrooms', 'baths': 'bathrooms', 'bathroom': 'bathrooms',
    'size': 'area_sqm', 'sqm': 'area_sqm', 'm2': 'area_sqm', 'neighbourhood': 'area', 'neighborhood': 'area',
    'location': 'area', 'phone': 'contact_phone', 'contact': 'contact_phone', 'period': 'rent_period',
    // подсказка, какие фото к строке (сервер её не читает — фото добавляются кнопкой после импорта)
    'photos': 'photo', 'image': 'photo', 'images': 'photo', 'picture': 'photo', 'file': 'photo',
  };
  final Map<String, int> _photosDone = {};
  String? _fileName;

  /// файл с устройства: Excel (.xlsx) или CSV / TSV / TXT → в то же поле, что и вставка
  Future<void> _chooseFile() async {
    final picked = await pickFile('.xlsx,.csv,.tsv,.txt,text/csv,text/plain,'
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    if (picked == null || !mounted) return;
    final (name, bytes) = picked;
    final low = name.toLowerCase();
    if (low.endsWith('.numbers') || low.endsWith('.xls') || low.endsWith('.ods')) {
      showSnack(context, 'Save the table as Excel (.xlsx) or CSV first, then choose that file');
      return;
    }
    String text;
    final sheet = low.endsWith('.xlsx') ? readXlsx(bytes) : null;
    if (low.endsWith('.xlsx') && sheet == null) {
      showSnack(context, 'Could not read this Excel file — try saving it as CSV');
      return;
    }
    if (sheet != null) {
      String clean(String c) => c.replaceAll(RegExp(r'[\t\r\n]+'), ' ').trim();
      text = sheet.map((r) => r.map(clean).join('\t')).join('\n');
    } else {
      text = utf8.decode(bytes, allowMalformed: true).replaceFirst('\uFEFF', '');
    }
    _text.text = text;
    setState(() => _fileName = name);
    _parse(text);
  }
  String? _photoBusy;
  String? _bulkStatus;

  static String _base(String name) {
    final n = name.trim().toLowerCase().split('/').last;
    final dot = n.lastIndexOf('.');
    return dot > 0 ? n.substring(0, dot) : n;
  }

  /// Все фото сразу: раскладываем по объявлениям по названиям файлов из колонки «photo»
  /// (через запятую можно несколько). Если названий нет, а фото столько же, сколько объявлений, —
  /// по одному по порядку строк.
  Future<void> _addAllPhotos() async {
    final saved = [for (final r in _result ?? const <ImportRowResult>[]) if (r.ok && r.id != null) r];
    if (saved.isEmpty) return;
    try {
      final files = await ImagePicker().pickMultiImage(imageQuality: 75, maxWidth: 1280, maxHeight: 1280);
      if (files.isEmpty || !mounted) return;
      setState(() => _bulkStatus = 'Reading ${files.length} photos…');
      final byName = <String, PickedPhoto>{};
      final inOrder = <PickedPhoto>[];
      for (final f in files) {
        var bytes = await f.readAsBytes();
        if (bytes.lengthInBytes > kMaxImageBytes) {
          final smaller = await makeThumb(bytes, width: 1280, quality: 75);
          if (smaller == null || smaller.lengthInBytes > kMaxImageBytes) continue;
          bytes = smaller;
        }
        final ph = PickedPhoto(f.name, bytes);
        byName[_base(f.name)] = ph;
        inOrder.add(ph);
      }
      // какие фото к какому объявлению
      final plan = <String, List<PickedPhoto>>{};
      final used = <PickedPhoto>{};
      for (final r in saved) {
        final row = r.row - 1 >= 0 && r.row - 1 < _rows.length ? _rows[r.row - 1] : const <String, dynamic>{};
        final names = (row['photo'] ?? '').toString().split(RegExp(r'[,;|\n]+')).map(_base).where((x) => x.isNotEmpty);
        final list = [for (final n in names) if (byName[n] != null) byName[n]!];
        if (list.isNotEmpty) {
          plan[r.id!] = list.take(10).toList();
          used.addAll(list);
        }
      }
      if (plan.isEmpty && inOrder.length == saved.length) {
        for (var i = 0; i < saved.length; i++) {
          plan[saved[i].id!] = [inOrder[i]];
          used.add(inOrder[i]);
        }
      }
      if (plan.isEmpty) {
        if (mounted) {
          setState(() => _bulkStatus = null);
          showSnack(
              context,
              'Could not match the photos. Put the file names in the "photo" column, '
              'or choose exactly ${saved.length} photos in the same order as the rows.');
        }
        return;
      }
      var i = 0;
      for (final e in plan.entries) {
        i++;
        if (!mounted) return;
        setState(() {
          _bulkStatus = 'Uploading $i of ${plan.length}…';
          _photoBusy = e.key;
        });
        final n = await context.read<AppState>().repo.adminSetDraftPhotos(e.key, e.value);
        if (mounted) setState(() => _photosDone[e.key] = n);
      }
      final left = inOrder.length - used.length;
      if (mounted) {
        setState(() => _bulkStatus = 'Photos added to ${plan.length} of ${saved.length} listings'
            '${left > 0 ? ' · $left photos did not match any row' : ''}');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _bulkStatus = null);
        showSnack(context, '$e');
      }
    } finally {
      if (mounted) setState(() => _photoBusy = null);
    }
  }

  Future<void> _addPhotos(String id) async {
    try {
      final files = await ImagePicker().pickMultiImage(imageQuality: 75, maxWidth: 1280, maxHeight: 1280);
      if (files.isEmpty || !mounted) return;
      final photos = <PickedPhoto>[];
      for (final f in files.take(10)) {
        var bytes = await f.readAsBytes();
        if (bytes.lengthInBytes > kMaxImageBytes) {
          final smaller = await makeThumb(bytes, width: 1280, quality: 75);
          if (smaller == null || smaller.lengthInBytes > kMaxImageBytes) continue;
          bytes = smaller;
        }
        photos.add(PickedPhoto(f.name, bytes));
      }
      if (photos.isEmpty || !mounted) return;
      setState(() => _photoBusy = id);
      final n = await context.read<AppState>().repo.adminSetDraftPhotos(id, photos);
      if (mounted) setState(() => _photosDone[id] = n);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _photoBusy = null);
    }
  }

  void _parse(String raw) {
    setState(() {
      _result = null;
      _parseError = null;
      _rows = const [];
      final lines = _splitRows(raw.trim());
      if (lines.isEmpty) return;
      final header = [
        for (final h in lines.first)
          (() {
            final k = h.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_|_$'), '');
            return _alias[k] ?? k;
          })()
      ];
      if (!header.contains('title') || !header.contains('price')) {
        _parseError = 'The first row must be column names, with at least "title" and "price".';
        return;
      }
      _rows = [
        for (final cells in lines.skip(1))
          if (cells.any((c) => c.trim().isNotEmpty))
            {for (var i = 0; i < header.length && i < cells.length; i++) header[i]: cells[i].trim()},
      ];
      if (_rows.length > 200) _parseError = 'Up to 200 rows at a time — split the table.';
    });
  }

  /// CSV (запятая / точка с запятой) или таблица, вставленная из Sheets/Excel (табуляция), с кавычками
  static List<List<String>> _splitRows(String raw) {
    if (raw.isEmpty) return const [];
    final first = raw.split('\n').first;
    final sep = first.contains('\t') ? '\t' : (first.split(';').length > first.split(',').length ? ';' : ',');
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (quoted) {
        if (ch == '"') {
          if (i + 1 < raw.length && raw[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            quoted = false;
          }
        } else {
          cell.write(ch);
        }
      } else if (ch == '"') {
        quoted = true;
      } else if (ch == sep) {
        row.add(cell.toString());
        cell.clear();
      } else if (ch == '\n') {
        row.add(cell.toString().replaceAll('\r', ''));
        cell.clear();
        rows.add(row);
        row = <String>[];
      } else {
        cell.write(ch);
      }
    }
    row.add(cell.toString().replaceAll('\r', ''));
    rows.add(row);
    return rows;
  }

  Future<void> _import() async {
    setState(() => _busy = true);
    try {
      final res = await context.read<AppState>().repo.adminImportDrafts(widget.target, _rows);
      if (mounted) setState(() => _result = res);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _human(String? e) {
    final s = e ?? '';
    if (s.contains('PRICE_REQUIRED')) return 'no price';
    if (s.contains('TITLE_REQUIRED')) return 'no title';
    if (s.contains('UNKNOWN_AREA')) return 'neighbourhood not found — check the spelling';
    if (s.contains('BAD_DEAL_TYPE')) return 'deal_type must be rent or sale';
    if (s.contains('BAD_PROPERTY_TYPE')) return 'property_type: house, apartment, townhouse, land, commercial, office or room';
    return s;
  }

  @override
  Widget build(BuildContext context) {
    final ok = _result?.where((r) => r.ok).length ?? 0;
    final bad = _result?.where((r) => !r.ok).toList() ?? const <ImportRowResult>[];
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text('Import listings for ${widget.target.name}',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: Zc.green)),
          const SizedBox(height: 6),
          const Text(
            'Choose an Excel (.xlsx) or CSV file, or copy the table from Google Sheets / Excel and paste it. '
            'The first row is column names. Every row becomes a draft in the agent\'s account — '
            'nothing is published. After saving you can add photos to each draft.',
            style: TextStyle(fontSize: 13.5, color: Zc.grey, height: 1.35),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(const ClipboardData(text: _template));
                if (context.mounted) showSnack(context, 'Template copied — paste it into Google Sheets');
              },
              icon: const Icon(ZI.copy, size: 16, color: Zc.orange),
              label: const Text('Copy a template', style: TextStyle(color: Zc.orange)),
            ),
          ),
          if (kIsWeb) ...[
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                side: const BorderSide(color: Zc.green),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _busy || _result != null ? null : _chooseFile,
              icon: const Icon(ZI.fileText, size: 18, color: Zc.green),
              label: Text(_fileName == null ? 'Choose a file (Excel or CSV)' : 'File: $_fileName — choose another',
                  style: const TextStyle(color: Zc.green, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 8),
            const Text('…or paste the table here:', style: TextStyle(fontSize: 12.5, color: Zc.grey)),
            const SizedBox(height: 4),
          ],
          TextField(
            controller: _text,
            maxLines: 8,
            minLines: 5,
            onChanged: _parse,
            style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
            decoration: const InputDecoration(hintText: 'title  deal_type  property_type  price  …'),
          ),
          const SizedBox(height: 8),
          if (_parseError != null) Text(_parseError!, style: const TextStyle(color: Color(0xFFD64545)))
          else if (_rows.isNotEmpty && _result == null)
            Text('${_rows.length} listings found. First: "${_rows.first['title'] ?? ''}"',
                style: const TextStyle(color: Zc.green)),
          if (_result != null) ...[
            Text('$ok saved as drafts${bad.isEmpty ? '' : ', ${bad.length} not saved:'}',
                style: const TextStyle(fontWeight: FontWeight.w600, color: Zc.green)),
            for (final r in bad)
              Text('Row ${r.row + 1}: ${_human(r.error)}', style: const TextStyle(fontSize: 13, color: Color(0xFFD64545))),
            if (ok > 0) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: Zc.orange, minimumSize: const Size.fromHeight(48)),
                onPressed: _photoBusy != null ? null : _addAllPhotos,
                icon: const Icon(ZI.photos, size: 18, color: Colors.white),
                label: const Text('Add all photos at once'),
              ),
              const SizedBox(height: 6),
              Text(
                _bulkStatus ??
                    'Select all photos together — they are sorted by the file names in the "photo" column. '
                        'No names? Choose one photo per listing, in the same order as the rows.',
                style: TextStyle(fontSize: 12.5, color: _bulkStatus != null ? Zc.green : Zc.grey, height: 1.35),
              ),
              const SizedBox(height: 10),
              const Text('Or one listing at a time (up to 10 photos, the first one is the cover):',
                  style: TextStyle(fontSize: 13.5, color: Zc.grey)),
              const SizedBox(height: 6),
              for (final r in _result!.where((r) => r.ok && r.id != null))
                Builder(builder: (_) {
                  final row = r.row - 1 >= 0 && r.row - 1 < _rows.length ? _rows[r.row - 1] : const <String, dynamic>{};
                  final hint = (row['photo'] ?? '').toString().trim();
                  final done = _photosDone[r.id];
                  final busy = _photoBusy == r.id;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Zc.chip),
                    ),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${row['title'] ?? 'Row ${r.row}'}',
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          Text(
                              done != null
                                  ? '✓ $done ${done == 1 ? 'photo' : 'photos'} added'
                                  : (hint.isEmpty ? 'No photos yet' : 'Photos: $hint'),
                              style: TextStyle(fontSize: 12, color: done != null ? Zc.green : Zc.grey)),
                        ]),
                      ),
                      TextButton.icon(
                        onPressed: busy || _photoBusy != null ? null : () => _addPhotos(r.id!),
                        icon: busy
                            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(ZI.camera, size: 16, color: Zc.orange),
                        label: Text(done != null ? 'Change' : 'Add photos',
                            style: const TextStyle(color: Zc.orange)),
                      ),
                    ]),
                  );
                }),
            ],
          ],
          const SizedBox(height: 14),
          if (_result == null)
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Zc.green, minimumSize: const Size.fromHeight(48)),
              onPressed: _busy || _rows.isEmpty || _parseError != null ? null : _import,
              child: Text(_busy ? 'Saving…' : 'Save ${_rows.length} drafts'),
            )
          else
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Zc.green, minimumSize: const Size.fromHeight(48)),
              onPressed: () => Navigator.pop(context, ok > 0),
              child: const Text('Done'),
            ),
        ]),
      ),
    );
  }
}

/// «Prepare a profile for an agent» — приглашение «забрать профиль» (045)
class _InvitesTool extends StatefulWidget {
  const _InvitesTool();

  @override
  State<_InvitesTool> createState() => _InvitesToolState();
}

class _InvitesToolState extends State<_InvitesTool> {
  late Future<List<AgentInvite>> _f = context.read<AppState>().repo.adminInvites();
  bool _open = false;

  void _reload() => setState(() => _f = context.read<AppState>().repo.adminInvites());

  static String _link(String token) => '${AppConfig.siteUrl ?? 'https://zumihome.com'}/?claim=$token';

  Future<void> _showLink(String name, String token) async {
    final link = _link(token);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Invite link for $name'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Works once, for 7 days, only with the phone number you entered. '
              'Copy it now — Zumi keeps only a fingerprint of it and cannot show it again.',
              style: TextStyle(fontSize: 13.5, color: Zc.grey)),
          const SizedBox(height: 10),
          SelectableText(link, style: const TextStyle(fontSize: 13)),
        ]),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link));
              if (ctx.mounted) showSnack(ctx, 'Link copied');
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => showShareSheet(ctx,
                text: 'Hi $name! Your Zumi profile and listings are ready — open the link, confirm your phone and publish:',
                link: link),
            child: const Text('Send'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
        ],
      ),
    );
  }

  Future<void> _create() async {
    final name = TextEditingController();
    final agency = TextEditingController();
    final phone = TextEditingController(text: '+260 ');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Prepare a profile for an agent'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Only with the agent\'s agreement. They take the profile by confirming this phone number.',
              style: TextStyle(fontSize: 13, color: Zc.grey)),
          const SizedBox(height: 16),
          TextField(
              controller: name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Agent\'s full name')),
          const SizedBox(height: 12),
          TextField(
              controller: agency,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Agency (optional)')),
          const SizedBox(height: 12),
          TextField(
              controller: phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Phone', hintText: '+260 97 123 4567')),
          const SizedBox(height: 4),
          const Text('With country code, e.g. +260 for Zambia', style: TextStyle(fontSize: 12, color: Zc.grey)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final (_, token) = await context.read<AppState>().repo.adminCreateInvite(
          name.text.trim(), agency.text.trim().isEmpty ? null : agency.text.trim(), phone.text.trim());
      if (!mounted) return;
      _reload();
      await _showLink(name.text.trim(), token);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          child: Row(children: [
            const Icon(ZI.badge, color: Zc.green),
            const SizedBox(width: 10),
            const Expanded(
              child: Text('Agent profiles prepared by the team',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Zc.green)),
            ),
            Icon(_open ? Icons.expand_less : Icons.expand_more, color: Zc.green),
          ]),
        ),
        if (_open) ...[
          const SizedBox(height: 6),
          const Text(
            'For an agent without a Zumi account: enter their name and phone, prepare listings, send the link. '
            'They confirm the phone and the profile becomes theirs. Unused links and drafts are deleted after 30 days.',
            style: TextStyle(fontSize: 13, color: Zc.grey, height: 1.35),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Zc.green),
            onPressed: _create,
            icon: const Icon(ZI.plus, size: 18),
            label: const Text('Prepare a profile'),
          ),
          const SizedBox(height: 10),
          FutureBuilder<List<AgentInvite>>(
            future: _f,
            builder: (context, snap) {
              if (snap.hasError) {
                return const Text('Run migrations 044 and 045 to turn this on.', style: TextStyle(color: Zc.grey));
              }
              final list = snap.data ?? const <AgentInvite>[];
              if (list.isEmpty) return const SizedBox.shrink();
              return Column(children: [
                for (final i in list)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Zc.bg, borderRadius: BorderRadius.circular(12)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${i.fullName}${i.agencyName == null ? '' : ' · ${i.agencyName}'}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                        '${i.phone} · ${i.drafts} drafts · ${switch (i.status) {
                          'open' => 'link works until ${i.expiresAt.day}.${i.expiresAt.month}',
                          'expired' => 'link expired',
                          'claimed' => 'taken by the agent ✓',
                          _ => 'cancelled',
                        }}${i.createdBy == null ? '' : ' · by ${i.createdBy}'}',
                        style: const TextStyle(fontSize: 12.5, color: Zc.grey),
                      ),
                      if (i.status == 'open' || i.status == 'expired')
                        Wrap(spacing: 4, children: [
                          _DraftActions(
                            target: DraftTarget(inviteId: i.id, name: i.fullName, phone: i.phone),
                            onDone: _reload,
                          ),
                          TextButton(
                            onPressed: () async {
                              try {
                                final t = await context.read<AppState>().repo.adminInviteNewLink(i.id);
                                if (!mounted) return;
                                _reload();
                                await _showLink(i.fullName, t);
                              } catch (e) {
                                if (mounted) showSnack(context, '$e');
                              }
                            },
                            child: const Text('New link'),
                          ),
                          TextButton(
                            onPressed: () async {
                              try {
                                await context.read<AppState>().repo.adminCancelInvite(i.id);
                                _reload();
                              } catch (e) {
                                if (mounted) showSnack(context, '$e');
                              }
                            },
                            child: const Text('Cancel invite', style: TextStyle(color: Color(0xFFD64545))),
                          ),
                        ]),
                    ]),
                  ),
              ]);
            },
          ),
        ],
      ]),
    );
  }
}
