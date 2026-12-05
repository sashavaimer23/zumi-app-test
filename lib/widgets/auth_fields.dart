import 'package:flutter/material.dart';

import '../theme.dart';

/// Частые почтовые домены — по ним ловим опечатки («gmial.com» → «gmail.com»)
const _kDomains = [
  'gmail.com', 'yahoo.com', 'hotmail.com', 'outlook.com', 'icloud.com', 'live.com', 'ymail.com',
  'aol.com', 'protonmail.com', 'proton.me', 'mail.ru', 'yandex.ru', 'yahoo.co.uk', 'hotmail.co.uk',
  'googlemail.com', 'me.com', 'msn.com', 'zamtel.zm', 'zamnet.zm',
];

int _distance(String a, String b) {
  if (a == b) return 0;
  final v0 = List<int>.generate(b.length + 1, (i) => i);
  final v1 = List<int>.filled(b.length + 1, 0);
  for (var i = 0; i < a.length; i++) {
    v1[0] = i + 1;
    for (var j = 0; j < b.length; j++) {
      final cost = a[i] == b[j] ? 0 : 1;
      v1[j + 1] = [v1[j] + 1, v0[j + 1] + 1, v0[j] + cost].reduce((x, y) => x < y ? x : y);
    }
    for (var j = 0; j <= b.length; j++) {
      v0[j] = v1[j];
    }
  }
  return v0[b.length];
}

/// Подсказка, если в почте похоже на опечатку: «john@gmial.com» → «john@gmail.com». Иначе null.
String? suggestEmail(String raw) {
  final e = raw.trim().toLowerCase();
  final at = e.lastIndexOf('@');
  if (at < 1 || at == e.length - 1) return null;
  final user = e.substring(0, at);
  var domain = e.substring(at + 1);
  if (_kDomains.contains(domain)) return null;
  // «gmailcom» → «gmail.com»
  final noDot = _kDomains.firstWhere((d) => d.replaceAll('.', '') == domain, orElse: () => '');
  if (noDot.isNotEmpty) return '$user@$noDot';
  // «gmail.con», «gmail.co», «gmail.cm» и т.п.
  String? best;
  var bestD = 3;
  for (final d in _kDomains) {
    final dist = _distance(domain, d);
    if (dist < bestD) {
      bestD = dist;
      best = d;
    }
  }
  // не трогаем настоящие рабочие домены (например, company.co.zm): только очень близкие к популярным
  if (best != null && bestD <= (best.length >= 9 ? 2 : 1)) return '$user@$best';
  return null;
}

bool isValidEmail(String v) => RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$').hasMatch(v.trim());

/// Поле почты: правильная клавиатура, автозаполнение и подсказка «Did you mean …?»
class EmailField extends StatefulWidget {
  const EmailField({super.key, required this.controller, this.label, this.helper, this.onSubmitted, this.validate = true});
  final TextEditingController controller;
  final String? label;
  final String? helper;
  final VoidCallback? onSubmitted;
  final bool validate;

  @override
  State<EmailField> createState() => _EmailFieldState();
}

class _EmailFieldState extends State<EmailField> {
  String? _suggest;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // подсказываем, когда человек ушёл из поля (не мешаем, пока печатает)
    _focus.addListener(() {
      if (!_focus.hasFocus) setState(() => _suggest = suggestEmail(widget.controller.text));
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _suggest;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextFormField(
        controller: widget.controller,
        focusNode: _focus,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.next,
        autofillHints: const [AutofillHints.email],
        decoration: InputDecoration(labelText: widget.label, hintText: 'you@example.com', helperText: widget.helper,
            helperMaxLines: 2),
        onChanged: (_) {
          if (_suggest != null) setState(() => _suggest = null);
        },
        onFieldSubmitted: (_) {
          setState(() => _suggest = suggestEmail(widget.controller.text));
          widget.onSubmitted?.call();
        },
        validator: widget.validate ? (v) => isValidEmail(v ?? '') ? null : 'Enter a valid email' : null,
      ),
      if (s != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() {
              widget.controller.text = s;
              _suggest = null;
            }),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(10)),
              child: Text.rich(
                TextSpan(style: const TextStyle(fontSize: 14, color: Zc.text), children: [
                  const TextSpan(text: 'Did you mean '),
                  TextSpan(text: s, style: const TextStyle(fontWeight: FontWeight.w700)),
                  const TextSpan(text: '?  '),
                  const TextSpan(
                      text: 'Fix it',
                      style: TextStyle(color: Zc.orange, fontWeight: FontWeight.w700, decoration: TextDecoration.underline)),
                ]),
              ),
            ),
          ),
        ),
    ]);
  }
}

/// Пароль с «глазком»; для регистрации — подсказка, что браузер может придумать и запомнить пароль
class PasswordField extends StatefulWidget {
  const PasswordField({super.key, required this.controller, this.newPassword = false, this.label, this.onSubmitted});
  final TextEditingController controller;
  final bool newPassword;
  final String? label;
  final VoidCallback? onSubmitted;

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _show = false;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: widget.controller,
      obscureText: !_show,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: [widget.newPassword ? AutofillHints.newPassword : AutofillHints.password],
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.newPassword ? 'At least 6 characters' : 'Your password',
        suffixIcon: IconButton(
          tooltip: _show ? 'Hide password' : 'Show password',
          icon: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined, color: Zc.grey),
          onPressed: () => setState(() => _show = !_show),
        ),
      ),
      validator: (v) => (v ?? '').length < 6 ? 'At least 6 characters' : null,
      onFieldSubmitted: (_) => widget.onSubmitted?.call(),
    );
  }
}
