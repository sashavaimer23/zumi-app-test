import 'package:flutter/material.dart';

import '../screens/legal_screen.dart';
import '../theme.dart';
import 'common.dart';
import 'zicons.dart';

/// Общие части регистрации: обычная форма (почта + пароль) и экран «Finish setting up»
/// после входа через Google используют одни и те же поля и одно и то же согласие.

/// Подпись поля: «*» — обязательно, «(optional)» — можно пропустить
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key, this.required = false, this.optional = false});
  final String text;
  final bool required;
  final bool optional;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text.rich(
          TextSpan(children: [
            TextSpan(text: text),
            if (required) const TextSpan(text: ' *', style: TextStyle(color: Zc.orange, fontWeight: FontWeight.w700)),
            if (optional)
              const TextSpan(
                  text: '  (optional)', style: TextStyle(color: Zc.grey, fontSize: 14, fontWeight: FontWeight.w400)),
          ]),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Zc.text),
        ),
      );
}

/// «I am»: собственник или агент
class RolePicker extends StatelessWidget {
  const RolePicker({super.key, required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Column(children: [
        // большинство просто ищет жильё — самый короткий путь, первым
        _card('seeker', 'Looking for a home', 'I want to rent or buy — quick sign-up, no phone needed', ZI.search),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _card('owner', 'Owner', 'I list my own property', ZI.house)),
          const SizedBox(width: 12),
          Expanded(child: _card('agent', 'Agent', 'I list for clients', ZI.badge)),
        ]),
        const SizedBox(height: 12),
        _card('agency', 'Agency', 'A company with several agents — one shared page and listing limit', ZI.users),
      ]);

  Widget _card(String role, String title, String sub, IconData icon) {
    final on = value == role;
    return GestureDetector(
      onTap: () => onChanged(role),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: on ? Zc.orangeSoft : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: on ? Zc.orange : Zc.green, width: on ? 1.6 : 0.8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, color: Zc.green),
            const Spacer(),
            RadioDot(selected: on, size: 20),
          ]),
          const SizedBox(height: 10),
          Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Zc.green)),
          Text(sub, style: const TextStyle(fontSize: 12, color: Zc.grey)),
        ]),
      ),
    );
  }
}

/// Регистрация агентства: название компании и номер регистрации фирмы в ZIEA
class AgencyFields extends StatelessWidget {
  const AgencyFields({super.key, required this.name, required this.firmNo});
  final TextEditingController name;
  final TextEditingController firmNo;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const FieldLabel('Agency name', required: true),
        TextFormField(
          controller: name,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'e.g. Copper Homes Realty'),
          validator: (v) => (v ?? '').trim().length < 2 ? 'Enter the agency name' : null,
        ),
        const SizedBox(height: 18),
        const FieldLabel('ZIEA firm registration number', optional: true),
        TextFormField(
          controller: firmNo,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'Company registration with ZIEA — or leave empty'),
          validator: (v) => (v ?? '').trim().length > 40 ? 'Too long' : null,
        ),
        const SizedBox(height: 6),
        const Text(
            'After sign-up you can invite your agents with a link. The whole agency shares one listing limit '
            '(25 free listings for the whole agency) and gets its own page.',
            style: TextStyle(fontSize: 12, color: Zc.grey, height: 1.35)),
        const SizedBox(height: 18),
      ]);
}

/// Подсказка под полем лицензии ZIEA
const kLicenceHint = 'Not required to sign up — you can add it later in Profile. Agents with a checked ZIEA licence '
    'get the "Licensed agent" badge and can post up to 15 listings.';

/// Обязательная галочка: условия, политика и хранение данных вне Замбии (дата согласия хранится на сервере)
class ConsentCheck extends StatelessWidget {
  const ConsentCheck({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Checkbox(value: value, activeColor: Zc.orange, onChanged: (v) => onChanged(v ?? false)),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            // одним абзацем, чтобы строки переносились естественно
            child: Text.rich(
              TextSpan(style: const TextStyle(fontSize: 13, color: Zc.text, height: 1.4), children: [
                const TextSpan(text: 'I agree to the '),
                WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: _link('Terms of Service', () => openLegal(context, LegalDoc.terms)),
                ),
                const TextSpan(text: ' and '),
                WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: _link('Privacy Policy', () => openLegal(context, LegalDoc.privacy)),
                ),
                const TextSpan(text: '.'),
                const TextSpan(text: ' *', style: TextStyle(color: Zc.orange, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ),
      ]);

  Widget _link(String text, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Text(text, style: const TextStyle(fontSize: 13, color: Zc.green, decoration: TextDecoration.underline)),
      );
}

/// Отдельное согласие на хранение данных за пределами Замбии (закон о защите данных Замбии) — обязательно
class DataConsentCheck extends StatelessWidget {
  const DataConsentCheck({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Checkbox(value: value, activeColor: Zc.orange, onChanged: (v) => onChanged(v ?? false)),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text.rich(
              TextSpan(style: const TextStyle(fontSize: 13, color: Zc.text, height: 1.4), children: [
                const TextSpan(text: 'I agree that Zumi stores my data on trusted cloud servers outside Zambia. '),
                WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: GestureDetector(
                    onTap: () => openLegal(context, LegalDoc.privacy),
                    child: const Text('Learn more',
                        style: TextStyle(fontSize: 13, color: Zc.green, decoration: TextDecoration.underline)),
                  ),
                ),
                const TextSpan(text: ' *', style: TextStyle(color: Zc.orange, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ),
      ]);
}

/// Строка «галочка + текст»: квадрат на уровне первой строки, весь ряд нажимается
class CheckRow extends StatelessWidget {
  const CheckRow({super.key, required this.value, required this.onChanged, required this.child});
  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => onChanged(!value),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 22,
              height: 20,
              child: Checkbox(
                value: value,
                activeColor: Zc.orange,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                onChanged: (v) => onChanged(v ?? false),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: child),
          ]),
        ),
      );
}

/// 052: одна обязательная галочка вместо двух — условия, политика и хранение данных вне Замбии
/// (на сервер по-прежнему уходят оба согласия с датой)
class AgreeAllCheck extends StatelessWidget {
  const AgreeAllCheck({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool> onChanged;

  Widget _link(BuildContext context, String text, LegalDoc doc) => GestureDetector(
        onTap: () => openLegal(context, doc),
        child: Text(text, style: const TextStyle(fontSize: 13.5, color: Zc.green, decoration: TextDecoration.underline)),
      );

  @override
  Widget build(BuildContext context) => CheckRow(
        value: value,
        onChanged: onChanged,
        child: Text.rich(
          TextSpan(style: const TextStyle(fontSize: 13.5, color: Zc.text, height: 1.4), children: [
            const TextSpan(text: 'I agree to the '),
            WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: _link(context, 'Terms', LegalDoc.terms)),
            const TextSpan(text: ' and '),
            WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: _link(context, 'Privacy Policy', LegalDoc.privacy)),
            const TextSpan(text: ', and that Zumi keeps my data on trusted cloud servers outside Zambia.'),
            const TextSpan(text: ' *', style: TextStyle(color: Zc.orange, fontWeight: FontWeight.w700)),
          ]),
        ),
      );
}

/// Новости и предложения — по желанию, по умолчанию выключено
class MarketingCheck extends StatelessWidget {
  const MarketingCheck({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => CheckRow(
        value: value,
        onChanged: onChanged,
        child: const Text(
          'Send me Zumi news and offers by email (optional). You can turn this off any time in Settings.',
          style: TextStyle(fontSize: 13.5, color: Zc.text, height: 1.4),
        ),
      );
}

/// Кнопка «Continue with Google» (цветная «G» нарисована, без загрузки картинок)
class GoogleButton extends StatelessWidget {
  const GoogleButton({super.key, required this.onPressed, this.loading = false});
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        height: 52,
        child: OutlinedButton(
          onPressed: loading ? null : onPressed,
          style: OutlinedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: Zc.text,
            side: const BorderSide(color: Zc.lightGrey, width: 1.2),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          child: loading
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4))
              : const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  SizedBox(width: 20, height: 20, child: CustomPaint(painter: _GoogleG())),
                  SizedBox(width: 12),
                  Text('Continue with Google', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ]),
        ),
      );
}

class _GoogleG extends CustomPainter {
  const _GoogleG();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final stroke = s * 0.2;
    final r = (s - stroke) / 2;
    final c = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCircle(center: c, radius: r);
    Paint p(Color col) => Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    const deg = 3.14159265 / 180;
    // красный сверху, жёлтый слева, зелёный снизу, синий справа + перекладина
    canvas.drawArc(rect, -150 * deg, 110 * deg, false, p(const Color(0xFFEA4335)));
    canvas.drawArc(rect, 150 * deg, 60 * deg, false, p(const Color(0xFFFBBC05)));
    canvas.drawArc(rect, 45 * deg, 105 * deg, false, p(const Color(0xFF34A853)));
    canvas.drawArc(rect, 0, 45 * deg, false, p(const Color(0xFF4285F4)));
    canvas.drawLine(c, Offset(c.dx + r + stroke / 2, c.dy),
        Paint()
          ..color = const Color(0xFF4285F4)
          ..strokeWidth = stroke);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Кнопка «Continue with Facebook» (фирменный синий, «f» нарисована шрифтом)
class FacebookButton extends StatelessWidget {
  const FacebookButton({super.key, required this.onPressed, this.loading = false});
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        height: 52,
        child: FilledButton(
          onPressed: loading ? null : onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1877F2),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          child: loading
              ? const SizedBox(
                  width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
              : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.bottomCenter,
                    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                    child: const Text('f',
                        style: TextStyle(
                            color: Color(0xFF1877F2), fontSize: 19, fontWeight: FontWeight.w900, height: 1.05)),
                  ),
                  const SizedBox(width: 12),
                  const Text('Continue with Facebook', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ]),
        ),
      );
}

/// Разделитель «or»
class OrDivider extends StatelessWidget {
  const OrDivider({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Row(children: [
          Expanded(child: Divider(color: Zc.lightGrey)),
          Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('or', style: TextStyle(color: Zc.grey))),
          Expanded(child: Divider(color: Zc.lightGrey)),
        ]),
      );
}
