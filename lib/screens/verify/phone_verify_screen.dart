import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../features.dart';
import '../../models/models.dart';
import '../../state/app_state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/zicons.dart';
import '../../widgets/phone_field.dart';

/// Подтверждение кодом: WhatsApp, SMS или email (человек выбирает сам).
/// Значок «телефон подтверждён» даётся только за код через WhatsApp или SMS.
/// Возвращает true через Navigator.pop, если телефон подтверждён.
class PhoneVerifyScreen extends StatefulWidget {
  const PhoneVerifyScreen({super.key, this.afterSignup = false, this.reason, this.whatsappOnly = false, this.onDone});

  /// 052: экран внутри регистрации — без своей шапки; вместо «закрыть» зовём onDone(подтверждён ли)
  final ValueChanged<bool>? onDone;

  /// «Забрать профиль»: номер подтверждается только через WhatsApp (SMS-отправителя можно подделать)
  final bool whatsappOnly;

  /// Своё пояснение сверху (например, «подтвердите номер из приглашения»)
  final String? reason;

  /// Показан сразу после регистрации — тогда есть кнопка «Skip for now»
  final bool afterSignup;

  @override
  State<PhoneVerifyScreen> createState() => _PhoneVerifyScreenState();
}

class _PhoneVerifyScreenState extends State<PhoneVerifyScreen> with WidgetsBindingObserver {
  late final _phone = TextEditingController(text: _initialPhone());
  final _code = TextEditingController();
  late final _email = TextEditingController(text: context.read<AppState>().user?.email ?? '');
  String _channel = 'whatsapp'; // whatsapp | sms | email
  bool _codeSent = false;
  bool _testMode = false;
  bool _loading = false;
  String _sentTo = '';

  // ---- человек сам отправляет нам код: WhatsApp (027) или SMS (048) ----
  bool get _smsOn => Features.smsVerifyNumber != null && !widget.whatsappOnly;
  bool get _waMode =>
      (Features.waVerifyNumber != null || _smsOn) && !context.read<AppState>().repo.isDemo && !_useCode;
  String _via = 'whatsapp'; // куда человек отправляет код сейчас: whatsapp | sms
  String? _smsNumber;
  DateTime? _startedAt;
  String? _problem; // 050: taken | expired — показать понятно, а не ждать бесконечно
  /// «Нет WhatsApp» → код (работает, пока включён тестовый режим кодов 123456;
  /// когда он выключен, сервер настоящие SMS не шлёт — тогда возвращаем к WhatsApp)
  bool _useCode = false;
  String? _waCode;
  String? _waNumber;
  Timer? _waPoll;
  DateTime? _waUntil;
  bool _checking = false;

  String _initialPhone() {
    return context.read<AppState>().user?.phone ?? '';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  /// вернулся из WhatsApp / Сообщений — сразу проверяем (быстрее, чем ждать следующей проверки)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _waCode != null) _checkConfirmed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _waPoll?.cancel();
    _phone.dispose();
    _code.dispose();
    _email.dispose();
    super.dispose();
  }

  /// +260 97 123 4567 → +260971234567; 0971234567 → +260971234567
  String? _normalize(String raw) {
    var d = raw.replaceAll(RegExp(r'[^0-9+]'), '');
    if (d.startsWith('0')) d = '+260${d.substring(1)}';
    if (!d.startsWith('+')) d = '+$d';
    return RegExp(r'^\+\d{10,15}$').hasMatch(d) ? d : null;
  }

  Future<void> _send() async {
    final String? dest;
    if (_channel == 'email') {
      final e = _email.text.trim();
      dest = RegExp(r'^\S+@\S+\.\S+$').hasMatch(e) ? e : null;
      if (dest == null) {
        showSnack(context, 'Enter a valid email');
        return;
      }
    } else {
      dest = _normalize(_phone.text);
      if (dest == null) {
        showSnack(context, 'Enter a valid phone number, e.g. +260 97 123 4567');
        return;
      }
    }
    setState(() => _loading = true);
    try {
      final test = await context.read<AppState>().repo.sendCode(_channel, dest);
      if (!mounted) return;
      if (!test && _useCode && _channel != 'email') {
        setState(() => _useCode = false);
        showSnack(context, 'Codes by SMS are not available yet — please confirm with WhatsApp.');
        return;
      }
      setState(() {
        _codeSent = true;
        _sentTo = dest!;
        _testMode = test;
      });
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _verify() async {
    if (_code.text.trim().length < 6) {
      showSnack(context, 'Enter the 6-digit code');
      return;
    }
    setState(() => _loading = true);
    try {
      await context.read<AppState>().repo.verifyCode(_channel, _sentTo, _code.text.trim());
      if (!mounted) return;
      if (_channel == 'email') {
        showSnack(context, 'Email confirmed. To get "Phone confirmed", use WhatsApp or SMS.');
        _finish(false);
      } else {
        showSnack(context, 'Phone number confirmed');
        _finish(true);
      }
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _finish(bool ok) {
    final cb = widget.onDone;
    if (cb != null) {
      cb(ok);
    } else {
      Navigator.pop(context, ok);
    }
  }

  Uri _waLink() => Uri.parse(
      'https://wa.me/$_waNumber?text=${Uri.encodeComponent('Zumi code $_waCode — please confirm my number')}');

  /// SMS с готовым текстом: на iPhone «sms:номер&body=», на Android «sms:номер?body=»
  Uri _smsLink() {
    final body = Uri.encodeComponent('Zumi code $_waCode');
    final sep = defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS ? '&' : '?';
    return Uri.parse('sms:+$_smsNumber${sep}body=$body');
  }

  Future<void> _openSms() async {
    final ok = await launchUrl(_smsLink());
    if (!ok && mounted) showSnack(context, 'Send the code shown below by SMS to the Zumi number.');
  }

  Future<void> _openCurrent() => _via == 'sms' ? _openSms() : _openWhatsApp();

  Future<void> _start(String via) async {
    setState(() => _loading = true);
    try {
      final r = await context.read<AppState>().repo.startPhoneCode(via: via);
      if (!mounted) return;
      setState(() {
        _via = via;
        _startedAt = DateTime.now();
        _problem = null;
        _waCode = r.code;
        _waNumber = r.waNumber;
        _smsNumber = r.smsNumber;
        _waUntil = DateTime.now().add(const Duration(minutes: 15));
      });
      if (via == 'sms' && _smsNumber == null) {
        setState(() => _waCode = null);
        showSnack(context, 'SMS confirmation is not available yet — please use WhatsApp.');
        return;
      }
      await _openCurrent();
      _waPoll?.cancel();
      _waPoll = Timer.periodic(const Duration(seconds: 2), (_) => _checkConfirmed());
    } on AppException catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openWhatsApp() async {
    final ok = await launchUrl(_waLink(), mode: LaunchMode.externalApplication);
    if (!ok && mounted) showSnack(context, 'Could not open WhatsApp. Send the code shown below to the Zumi number.');
  }

  /// Пришло ли сообщение: перечитываем профиль (номер подтверждает сервер, когда WhatsApp перешлёт сообщение)
  Future<void> _checkConfirmed({bool manual = false}) async {
    if (_checking) return;
    final until = _waUntil;
    if (until != null && DateTime.now().isAfter(until)) {
      _waPoll?.cancel();
      if (mounted) setState(() => _waCode = null);
      if (mounted) showSnack(context, 'The code expired. Tap the button again to get a new one.');
      return;
    }
    _checking = true;
    setState(() {}); // обновить «ждём…» и подсказку через 45 секунд
    final state = context.read<AppState>();
    // 050: сервер говорит, чем закончилось; без 050 — просто перечитываем профиль
    String? status;
    final code = _waCode;
    if (code != null) {
      try {
        status = await state.repo.phoneCodeStatus(code);
      } catch (_) {/* старая база — по-старому */}
    }
    if (status == 'taken' || (status == 'expired' && !manual && _waCode != null)) {
      _checking = false;
      _waPoll?.cancel();
      if (mounted) setState(() => _problem = status);
      return;
    }
    if (status == null || status == 'ok' || manual) {
      try {
        await state.repo.refreshUser();
      } catch (_) {/* попробуем ещё раз */}
    }
    _checking = false;
    if (!mounted) return;
    final u = state.user;
    // для «забрать профиль» номер, подтверждённый входящим SMS, не годится — ждём подтверждения через WhatsApp
    final done = (u?.phoneVerified ?? false) && (!widget.whatsappOnly || u?.phoneChannel != 'sms_in');
    if (done) {
      _waPoll?.cancel();
      showSnack(context, 'Phone number confirmed');
      _finish(true);
    } else if (manual) {
      setState(() {});
      showSnack(context, _via == 'sms'
          ? 'Not received yet. Make sure you pressed Send in Messages — an SMS can take up to a minute.'
          : 'Not received yet. Make sure you pressed Send in WhatsApp — it can take a few seconds.');
    }
  }

  String _prettyNumber(String digits) => '+$digits';

  Widget _whatsAppView() {
    final code = _waCode;
    Widget step(String n, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 26, height: 26,
              alignment: Alignment.center,
              decoration: const BoxDecoration(color: Zc.greenTint, shape: BoxShape.circle),
              child: Text(n, style: const TextStyle(color: Zc.green, fontWeight: FontWeight.w700, fontSize: 13)),
            ),
            const SizedBox(width: 12),
            Expanded(child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(text, style: const TextStyle(fontSize: 15, color: Zc.text, height: 1.35)),
            )),
          ]),
        );
    final waOn = Features.waVerifyNumber != null;
    final sms = _via == 'sms';
    Widget bigButton({required bool primary, required IconData icon, required String label, VoidCallback? onTap}) =>
        SizedBox(
          width: double.infinity,
          height: 54,
          child: primary
              ? FilledButton.icon(
                  onPressed: _loading ? null : onTap,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF25D366),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: _loading
                      ? const SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                      : Icon(icon, size: 22),
                  label: Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                )
              : OutlinedButton.icon(
                  onPressed: _loading ? null : onTap,
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Zc.green, width: 1.4),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: Icon(icon, size: 20, color: Zc.green),
                  label: Text(label,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Zc.green)),
                ),
        );
    final orRow = const Row(children: [
      Expanded(child: Divider(color: Zc.lightGrey)),
      Padding(padding: EdgeInsets.symmetric(horizontal: 10), child: Text('or', style: TextStyle(color: Zc.grey))),
      Expanded(child: Divider(color: Zc.lightGrey)),
    ]);
    return Scaffold(
      appBar: widget.onDone != null ? null : AppBar(
        automaticallyImplyLeading: !widget.afterSignup,
        actions: [
          if (widget.afterSignup)
            TextButton(
              onPressed: () => _finish(false),
              child: const Text('Skip for now', style: TextStyle(color: Zc.grey)),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(26, 10, 26, 40),
          children: [
            const Icon(ZI.mobile, size: 48, color: Zc.orange),
            const SizedBox(height: 18),
            Text(code == null ? 'Verify your phone' : (sms ? 'Press Send in Messages' : 'Press Send in WhatsApp'),
                style: zHeadline(context, size: 34)),
            if (widget.reason != null && code == null) ...[
              const SizedBox(height: 8),
              Text(widget.reason!, style: const TextStyle(fontSize: 15, color: Zc.orange, height: 1.35)),
            ],
            const SizedBox(height: 10),
            Text(
              code == null
                  ? 'You do this only once — send us one message and your number is confirmed by itself. '
                      'You need it to publish a listing and to see more than 3 phone numbers a day.'
                  : '${sms ? 'Messages' : 'WhatsApp'} opened with a ready message to Zumi. Send it, then come back here — '
                      'your number is confirmed by itself.',
              style: const TextStyle(color: Zc.grey, fontSize: 15, height: 1.4),
            ),
            const SizedBox(height: 22),
            if (code == null) ...[
              // способы: WhatsApp (бесплатно) и SMS (обычное SMS по вашему тарифу)
              if (waOn)
                bigButton(primary: true, icon: ZI.whatsapp, label: 'Confirm with WhatsApp', onTap: () => _start('whatsapp')),
              if (waOn && _smsOn) ...[const SizedBox(height: 14), orRow, const SizedBox(height: 14)],
              if (_smsOn)
                bigButton(primary: !waOn, icon: ZI.phone, label: 'Confirm by SMS', onTap: () => _start('sms')),
              if (_smsOn) ...[
                const SizedBox(height: 6),
                const Text('One normal SMS at your network\'s price. WhatsApp is free.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Zc.grey)),
              ],
              // SMS ещё не подключено — пока включён тестовый режим, работает код 123456
              if (!_smsOn && !widget.whatsappOnly && Features.otpTest) ...[
                const SizedBox(height: 14),
                orRow,
                const SizedBox(height: 14),
                bigButton(
                  primary: false,
                  icon: ZI.phone,
                  label: 'Get a code by SMS',
                  onTap: () => setState(() {
                    _waPoll?.cancel();
                    _useCode = true;
                    _channel = 'sms';
                  }),
                ),
              ],
              const SizedBox(height: 22),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                decoration: BoxDecoration(
                    color: Zc.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: Zc.lightGrey)),
                child: Column(children: [
                  step('1', 'Tap a button — WhatsApp or Messages opens with a ready message to Zumi.'),
                  step('2', 'Press Send from the phone number you want on Zumi — that number gets confirmed. '
                      'Two SIMs? Send from the SIM whose number you want on Zumi.'),
                  step('3', 'Come back here. It takes a few seconds.'),
                ]),
              ),
            ] else if (_problem != null) ...[
              // 050: понятный ответ вместо бесконечного ожидания
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: const Color(0xFFFDECEA), borderRadius: BorderRadius.circular(14)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_problem == 'taken' ? 'This number already has a Zumi account' : 'The code did not work',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Color(0xFFB3261E))),
                  const SizedBox(height: 6),
                  Text(
                    _problem == 'taken'
                        ? 'The number you sent from is already confirmed on another Zumi account. One number can belong '
                            'to one account. Sign in to that account — or send the message from a different number.'
                        : 'The code was changed, expired or already used. Tap the button below to get a new code '
                            'and send the ready message without editing it.',
                    style: const TextStyle(fontSize: 14, height: 1.4),
                  ),
                ]),
              ),
              const SizedBox(height: 16),
              bigButton(
                primary: true,
                icon: sms ? ZI.phone : ZI.whatsapp,
                label: 'Try again',
                onTap: () => _start(_via),
              ),
              Center(
                child: TextButton(
                  onPressed: () => setState(() {
                    _problem = null;
                    _waCode = null;
                  }),
                  child: const Text('Choose another way', style: TextStyle(color: Zc.grey)),
                ),
              ),
            ] else ...[
              if (MediaQuery.sizeOf(context).width >= 700) ...[
                // на компьютере: навести камеру телефона — и сообщение откроется готовым
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                        color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: Zc.lightGrey)),
                    child: Column(children: [
                      QrImageView(
                        data: sms ? 'SMSTO:+$_smsNumber:Zumi code $code' : _waLink().toString(),
                        size: 190,
                        eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Zc.green),
                        dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Zc.green),
                      ),
                      const SizedBox(height: 8),
                      Text('On a computer? Point your phone camera here —\n${sms ? 'Messages' : 'WhatsApp'} opens with the ready message.',
                          textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: Zc.grey, height: 1.35)),
                    ]),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              bigButton(
                primary: true,
                icon: sms ? ZI.phone : ZI.whatsapp,
                label: sms ? 'Open Messages again' : 'Open WhatsApp again',
                onTap: _openCurrent,
              ),
              const SizedBox(height: 18),
              const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 10),
                Text('Waiting for your message…', style: TextStyle(color: Zc.grey)),
              ]),
              const SizedBox(height: 8),
              Center(
                child: TextButton(
                  onPressed: _checking ? null : () => _checkConfirmed(manual: true),
                  child: const Text("I've sent it — check now", style: TextStyle(color: Zc.green, fontSize: 15)),
                ),
              ),
              if (_startedAt != null && DateTime.now().difference(_startedAt!).inSeconds >= 45) ...[
                // 050: дольше обычного — подсказать другой способ
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Zc.greenTint, borderRadius: BorderRadius.circular(12)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Taking longer than usual?',
                        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: Zc.green)),
                    const SizedBox(height: 4),
                    Text(
                      sms
                          ? 'Check that the SMS was sent (enough airtime, the right SIM). Or confirm with WhatsApp — it is free and quick.'
                          : 'Check that you pressed Send in WhatsApp and have internet. Or try another way.',
                      style: const TextStyle(fontSize: 13, height: 1.35),
                    ),
                    if ((sms && waOn) || (!sms && _smsOn))
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          style: TextButton.styleFrom(padding: EdgeInsets.zero),
                          onPressed: () => _start(sms ? 'whatsapp' : 'sms'),
                          child: Text(sms ? 'Use WhatsApp instead' : 'Use SMS instead',
                              style: const TextStyle(color: Zc.orange, fontWeight: FontWeight.w700)),
                        ),
                      ),
                  ]),
                ),
              ],
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(12)),
                child: Text(
                  sms
                      ? 'On a computer, or Messages did not open? Send an SMS with the text "Zumi code $code" '
                          'to ${_prettyNumber(_smsNumber!)} from your phone. The code works for 15 minutes.'
                      : 'WhatsApp did not open? Send the code $code to ${_prettyNumber(_waNumber!)} on WhatsApp. '
                          'The code works for 15 minutes.',
                  style: const TextStyle(fontSize: 13, height: 1.35),
                ),
              ),
              Center(
                child: TextButton(
                  onPressed: () => setState(() {
                    _waPoll?.cancel();
                    _waCode = null;
                  }),
                  child: const Text('Choose another way', style: TextStyle(color: Zc.grey)),
                ),
              ),
            ],
            const SizedBox(height: 20),
            const Text(
              'Something does not work? Write to us in Profile → Help & support and we will help you confirm it.',
              style: TextStyle(fontSize: 12, color: Zc.grey, height: 1.35),
            ),
          ],
        ),
      ),
    );
  }


  @override
  Widget build(BuildContext context) {
    if (_waMode) return _whatsAppView();
    final via = switch (_channel) { 'whatsapp' => 'WhatsApp', 'sms' => 'SMS', _ => 'email' };
    return Scaffold(
      appBar: widget.onDone != null ? null : AppBar(
        automaticallyImplyLeading: !widget.afterSignup,
        actions: [
          if (widget.afterSignup)
            TextButton(
              onPressed: () => _finish(false),
              child: const Text('Skip for now', style: TextStyle(color: Zc.grey)),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(26, 10, 26, 40),
          children: [
            const Icon(ZI.mobile, size: 48, color: Zc.orange),
            const SizedBox(height: 18),
            Text(_codeSent ? 'Enter the code' : 'Verify your phone', style: zHeadline(context, size: 34)),
            if (widget.reason != null && !_codeSent) ...[
              const SizedBox(height: 8),
              Text(widget.reason!, style: const TextStyle(fontSize: 15, color: Zc.orange, height: 1.35)),
            ],
            const SizedBox(height: 10),
            Text(
              _codeSent
                  ? 'We sent a 6-digit code by $via to $_sentTo'
                  : 'You confirm your phone only once. You need it to publish a listing and to see phone numbers '
                      'in listings — and your listings show "Number checked".',
              style: const TextStyle(color: Zc.grey, fontSize: 15, height: 1.4),
            ),
            if (_codeSent && _testMode) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(12)),
                child: const Text('Test mode: messages are not sent yet. Use the code 123456.',
                    style: TextStyle(fontSize: 13)),
              ),
            ],
            const SizedBox(height: 24),
            if (!_codeSent) ...[
              if (_useCode)
                const Text('Your phone number', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))
              else
                const Text('Where should we send the code?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              if (!_useCode) Wrap(spacing: 10, runSpacing: 10, children: [
                for (final (k, l) in const [('whatsapp', 'WhatsApp'), ('sms', 'SMS'), ('email', 'Email')])
                  ZChip(label: l, selected: _channel == k, onTap: () => setState(() => _channel = k)),
              ]),
              const SizedBox(height: 18),
              if (_channel == 'email') ...[
                const Text('Email', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(hintText: 'you@example.com'),
                  onSubmitted: (_) => _send(),
                ),
                const SizedBox(height: 8),
                const Text('An email code confirms your email only. The "Phone confirmed" badge needs WhatsApp or SMS.',
                    style: TextStyle(fontSize: 12, color: Zc.grey)),
              ] else ...[
                const Text('Phone number', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                PhoneField(controller: _phone),
              ],
              const SizedBox(height: 30),
              PrimaryButton(label: 'Send code', width: double.infinity, loading: _loading, onPressed: _send),
              if (_useCode)
                Center(
                  child: TextButton(
                    onPressed: () => setState(() => _useCode = false),
                    child: const Text('Back to WhatsApp', style: TextStyle(color: Zc.grey)),
                  ),
                ),
            ] else ...[
              TextField(
                controller: _code,
                keyboardType: TextInputType.number,
                autofocus: true,
                maxLength: 6,
                textAlign: TextAlign.center,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: const TextStyle(fontSize: 28, letterSpacing: 12),
                decoration: const InputDecoration(hintText: '······', counterText: ''),
                onSubmitted: (_) => _verify(),
              ),
              const SizedBox(height: 30),
              PrimaryButton(label: 'Verify', width: double.infinity, loading: _loading, onPressed: _verify),
              const SizedBox(height: 12),
              Center(
                child: TextButton(
                  onPressed: _loading ? null : () => setState(() => _codeSent = false),
                  child: const Text('Change number, method or resend code', style: TextStyle(color: Zc.green)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
