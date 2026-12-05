import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// Страна для номера: флаг, название, код
class PhoneCountry {
  const PhoneCountry(this.flag, this.name, this.dial);
  final String flag;
  final String name;
  final String dial; // без «+»
}

/// Замбия первая, потом соседи и страны, откуда чаще всего пишут; остальные — по алфавиту
const kPhoneCountries = <PhoneCountry>[
  PhoneCountry('🇿🇲', 'Zambia', '260'),
  PhoneCountry('🇿🇼', 'Zimbabwe', '263'),
  PhoneCountry('🇲🇼', 'Malawi', '265'),
  PhoneCountry('🇧🇼', 'Botswana', '267'),
  PhoneCountry('🇿🇦', 'South Africa', '27'),
  PhoneCountry('🇹🇿', 'Tanzania', '255'),
  PhoneCountry('🇨🇩', 'DR Congo', '243'),
  PhoneCountry('🇲🇿', 'Mozambique', '258'),
  PhoneCountry('🇳🇦', 'Namibia', '264'),
  PhoneCountry('🇦🇴', 'Angola', '244'),
  PhoneCountry('🇰🇪', 'Kenya', '254'),
  PhoneCountry('🇺🇬', 'Uganda', '256'),
  PhoneCountry('🇷🇼', 'Rwanda', '250'),
  PhoneCountry('🇧🇮', 'Burundi', '257'),
  PhoneCountry('🇪🇹', 'Ethiopia', '251'),
  PhoneCountry('🇳🇬', 'Nigeria', '234'),
  PhoneCountry('🇬🇭', 'Ghana', '233'),
  PhoneCountry('🇪🇬', 'Egypt', '20'),
  PhoneCountry('🇲🇺', 'Mauritius', '230'),
  PhoneCountry('🇦🇪', 'United Arab Emirates', '971'),
  PhoneCountry('🇸🇦', 'Saudi Arabia', '966'),
  PhoneCountry('🇶🇦', 'Qatar', '974'),
  PhoneCountry('🇬🇧', 'United Kingdom', '44'),
  PhoneCountry('🇮🇪', 'Ireland', '353'),
  PhoneCountry('🇺🇸', 'United States / Canada', '1'),
  PhoneCountry('🇦🇺', 'Australia', '61'),
  PhoneCountry('🇩🇪', 'Germany', '49'),
  PhoneCountry('🇫🇷', 'France', '33'),
  PhoneCountry('🇳🇱', 'Netherlands', '31'),
  PhoneCountry('🇧🇪', 'Belgium', '32'),
  PhoneCountry('🇮🇹', 'Italy', '39'),
  PhoneCountry('🇪🇸', 'Spain', '34'),
  PhoneCountry('🇵🇹', 'Portugal', '351'),
  PhoneCountry('🇨🇭', 'Switzerland', '41'),
  PhoneCountry('🇸🇪', 'Sweden', '46'),
  PhoneCountry('🇳🇴', 'Norway', '47'),
  PhoneCountry('🇩🇰', 'Denmark', '45'),
  PhoneCountry('🇵🇱', 'Poland', '48'),
  PhoneCountry('🇹🇷', 'Turkey', '90'),
  PhoneCountry('🇷🇺', 'Russia', '7'),
  PhoneCountry('🇺🇦', 'Ukraine', '380'),
  PhoneCountry('🇮🇳', 'India', '91'),
  PhoneCountry('🇵🇰', 'Pakistan', '92'),
  PhoneCountry('🇧🇩', 'Bangladesh', '880'),
  PhoneCountry('🇨🇳', 'China', '86'),
  PhoneCountry('🇯🇵', 'Japan', '81'),
  PhoneCountry('🇰🇷', 'South Korea', '82'),
  PhoneCountry('🇸🇬', 'Singapore', '65'),
  PhoneCountry('🇧🇷', 'Brazil', '55'),
];

/// Разбор «+260 97 123 4567» → (Замбия, «971234567»). Без «+» — считаем замбийским (0 в начале убираем).
(PhoneCountry, String) splitPhone(String raw) {
  final t = raw.trim();
  final digits = t.replaceAll(RegExp(r'\D'), '');
  if (t.startsWith('+') || t.startsWith('00')) {
    final d = t.startsWith('00') ? digits.substring(2) : digits;
    // самый длинный подходящий код: «+2609…» — Замбия, а не «+2…»
    final sorted = [...kPhoneCountries]..sort((a, b) => b.dial.length.compareTo(a.dial.length));
    for (final c in sorted) {
      if (d.startsWith(c.dial)) return (c, d.substring(c.dial.length));
    }
    return (kPhoneCountries.first, d);
  }
  return (kPhoneCountries.first, digits.startsWith('0') ? digits.substring(1) : digits);
}

/// «971234567» → «97 123 4567» (группы 2-3-4; для длинных — по 3)
String formatLocal(String digits) {
  final d = digits.replaceAll(RegExp(r'\D'), '');
  if (d.length <= 2) return d;
  if (d.length <= 9) {
    final a = d.substring(0, 2);
    final b = d.substring(2, d.length.clamp(2, 5));
    final c = d.length > 5 ? d.substring(5) : '';
    return [a, b, c].where((s) => s.isNotEmpty).join(' ');
  }
  final parts = <String>[];
  for (var i = 0; i < d.length; i += 3) {
    parts.add(d.substring(i, (i + 3).clamp(0, d.length)));
  }
  return parts.join(' ');
}

/// Полный номер для сервера: «+260 97 123 4567». Пустой номер — пустая строка.
String composePhone(PhoneCountry c, String local) {
  var d = local.replaceAll(RegExp(r'\D'), '');
  if (d.startsWith('0')) d = d.substring(1); // «097…» → «97…»
  return d.isEmpty ? '' : '+${c.dial} ${formatLocal(d)}';
}

/// Проверка номера: 7–12 цифр после кода страны
String? validatePhone(String full, {bool required = true}) {
  final (_, local) = splitPhone(full);
  final n = local.replaceAll(RegExp(r'\D'), '').length;
  if (n == 0) return required ? 'Enter your phone number' : null;
  if (n < 7 || n > 12) return 'Check the number — e.g. 97 123 4567';
  return null;
}

/// Поле номера с выбором страны (по умолчанию Замбия, +260).
/// Пишет полный номер в [controller] («+260 97 123 4567»), так что заменяет обычное поле без переделок.
class PhoneField extends StatefulWidget {
  const PhoneField({
    super.key,
    required this.controller,
    this.required = true,
    this.validator,
    this.label,
    this.hint = '97 123 4567',
    this.onChanged,
    this.autofocus = false,
    this.enabled = true,
  });

  final TextEditingController controller;
  final bool required;
  final String? Function(String full)? validator;
  final String? label;
  final String hint;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final bool enabled;

  @override
  State<PhoneField> createState() => _PhoneFieldState();
}

class _PhoneFieldState extends State<PhoneField> {
  late PhoneCountry _country;
  final _local = TextEditingController();
  bool _writing = false;

  @override
  void initState() {
    super.initState();
    _readOuter();
    widget.controller.addListener(_outerChanged);
  }

  @override
  void didUpdateWidget(covariant PhoneField old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_outerChanged);
      widget.controller.addListener(_outerChanged);
      _readOuter();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_outerChanged);
    _local.dispose();
    super.dispose();
  }

  void _readOuter() {
    final (c, local) = splitPhone(widget.controller.text);
    _country = c;
    _local.text = formatLocal(local);
  }

  // номер подставили снаружи (например, из профиля) — показываем его
  void _outerChanged() {
    if (_writing) return;
    if (composePhone(_country, _local.text) == widget.controller.text.trim()) return;
    setState(_readOuter);
  }

  void _write() {
    final full = composePhone(_country, _local.text);
    _writing = true;
    widget.controller.text = full;
    _writing = false;
    widget.onChanged?.call(full);
  }

  Future<void> _pickCountry() async {
    final c = await showModalBottomSheet<PhoneCountry>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const _CountrySheet(),
    );
    if (c == null) return;
    setState(() => _country = c);
    _write();
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: _local,
      enabled: widget.enabled,
      autofocus: widget.autofocus,
      keyboardType: TextInputType.phone,
      autofillHints: const [AutofillHints.telephoneNumberNational],
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]')),
        _GroupDigits(),
      ],
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.hint,
        prefixIcon: InkWell(
          onTap: widget.enabled ? _pickCountry : null,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.only(left: 12, right: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(_country.flag, style: const TextStyle(fontSize: 20)),
              const SizedBox(width: 6),
              Text('+${_country.dial}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Zc.text)),
              const Icon(Icons.arrow_drop_down, color: Zc.grey),
              Container(width: 1, height: 22, color: Zc.lightGrey, margin: const EdgeInsets.only(left: 2)),
            ]),
          ),
        ),
      ),
      onChanged: (_) => _write(),
      validator: (_) {
        final full = composePhone(_country, _local.text);
        return validatePhone(full, required: widget.required) ?? widget.validator?.call(full);
      },
    );
  }
}

/// Пробелы между группами цифр прямо при наборе
class _GroupDigits extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    final f = formatLocal(digits.length > 1 && digits.startsWith('0') ? digits.substring(1) : digits);
    return TextEditingValue(text: f, selection: TextSelection.collapsed(offset: f.length));
  }
}

class _CountrySheet extends StatefulWidget {
  const _CountrySheet();

  @override
  State<_CountrySheet> createState() => _CountrySheetState();
}

class _CountrySheetState extends State<_CountrySheet> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase().replaceAll('+', '');
    final list = kPhoneCountries
        .where((c) => q.isEmpty || c.name.toLowerCase().contains(q) || c.dial.startsWith(q))
        .toList();
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.7,
          child: Column(children: [
            const SizedBox(height: 14),
            const Text('Choose a country', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: TextField(
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Search country or code', prefixIcon: Icon(Icons.search)),
                onChanged: (v) => setState(() => _q = v),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final c = list[i];
                  return ListTile(
                    leading: Text(c.flag, style: const TextStyle(fontSize: 24)),
                    title: Text(c.name),
                    trailing: Text('+${c.dial}', style: const TextStyle(color: Zc.grey, fontSize: 15)),
                    onTap: () => Navigator.pop(context, c),
                  );
                },
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
