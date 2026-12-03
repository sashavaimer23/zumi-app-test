import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'zicons.dart';

/// Район по введённому тексту: точное название или единственный район, который так начинается
/// («Kab» → Kabulonga). Иначе null — тогда ищем по тексту (название, улица).
Area? matchArea(String text, List<Area> areas) {
  final t = text.trim().toLowerCase();
  if (t.length < 2) return null;
  for (final a in areas) {
    if (a.name.toLowerCase() == t) return a;
  }
  final starts = areas.where((a) => a.name.toLowerCase().startsWith(t)).toList();
  return starts.length == 1 ? starts.first : null;
}

/// Строка поиска районов: подсказки, пока печатаешь («Kab» → Kabulonga), и крестик ✕ «стереть всё».
/// onSubmit(text, area): area — выбранный район (тогда ищем строго по району), иначе свободный текст.
class AreaSearchField extends StatefulWidget {
  const AreaSearchField({
    super.key,
    required this.controller,
    required this.onSubmit,
    this.hint = 'Search neighbourhoods…',
  });
  final TextEditingController controller;
  final void Function(String text, Area? area) onSubmit;
  final String hint;

  @override
  State<AreaSearchField> createState() => _AreaSearchFieldState();
}

class _AreaSearchFieldState extends State<AreaSearchField> {
  final _focus = FocusNode();
  List<Area> _areas = const [];

  @override
  void initState() {
    super.initState();
    context.read<AppState>().areas().then((a) {
      if (mounted) setState(() => _areas = a);
    }).catchError((_) {});
    widget.controller.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {}); // показать / спрятать крестик
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  Iterable<Area> _options(String text) {
    final t = text.trim().toLowerCase();
    if (t.isEmpty) return const [];
    final starts = <Area>[], inside = <Area>[];
    for (final a in _areas) {
      final n = a.name.toLowerCase();
      if (n.startsWith(t)) {
        starts.add(a);
      } else if (n.contains(t)) {
        inside.add(a);
      }
    }
    // уже выбран ровно этот район — список не нужен
    if (starts.length == 1 && starts.first.name.toLowerCase() == t && inside.isEmpty) return const [];
    return [...starts, ...inside].take(6);
  }

  void _submit(String text) {
    _focus.unfocus();
    final a = matchArea(text, _areas);
    if (a != null && widget.controller.text != a.name) {
      widget.controller.value = TextEditingValue(text: a.name, selection: TextSelection.collapsed(offset: a.name.length));
    }
    widget.onSubmit(a?.name ?? text.trim(), a);
  }

  @override
  Widget build(BuildContext context) {
    return RawAutocomplete<Area>(
      textEditingController: widget.controller,
      focusNode: _focus,
      displayStringForOption: (a) => a.name,
      optionsBuilder: (v) => _options(v.text),
      onSelected: (a) {
        _focus.unfocus();
        widget.onSubmit(a.name, a);
      },
      fieldViewBuilder: (context, ctrl, focus, _) => Row(children: [
        Expanded(
          child: TextField(
            controller: ctrl,
            focusNode: focus,
            textInputAction: TextInputAction.search,
            onSubmitted: _submit,
            decoration: InputDecoration(
              hintText: widget.hint,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              isDense: true,
            ),
          ),
        ),
        if (ctrl.text.isNotEmpty)
          IconButton(
            tooltip: 'Clear',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              ctrl.clear();
              focus.requestFocus();
            },
            icon: const Icon(ZI.close, size: 18, color: Zc.grey),
          ),
      ]),
      optionsViewBuilder: (context, onSelected, options) => Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Material(
            color: Colors.white,
            elevation: 8,
            shadowColor: Zc.shadow,
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340, maxHeight: 300),
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                shrinkWrap: true,
                children: [
                  for (final a in options)
                    InkWell(
                      onTap: () => onSelected(a),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(children: [
                          const Icon(ZI.pin, size: 18, color: Zc.orange),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(a.name,
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: Zc.text)),
                          ),
                          Text(a.city, style: const TextStyle(fontSize: 13, color: Zc.grey)),
                        ]),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
