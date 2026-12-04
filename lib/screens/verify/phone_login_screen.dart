import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/models.dart';
import '../../features.dart';
import '../../state/app_state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/zicons.dart';

/// 050: вход без пароля. Человек отправляет готовое сообщение с кодом со своего номера в WhatsApp —
/// сервер находит аккаунт, где этот номер подтверждён, и впускает. Подходит, если забыл пароль или почту.
class PhoneLoginScreen extends StatefulWidget {
  const PhoneLoginScreen({super.key});

  @override
  State<PhoneLoginScreen> createState() => _PhoneLoginScreenState();
}

class _PhoneLoginScreenState extends State<PhoneLoginScreen> with WidgetsBindingObserver {
  String? _code, _secret, _wa;
  DateTime? _startedAt;
  Timer? _poll;
  bool _loading = false;
  bool _checking = false;
  String? _problem; // no_account | expired | sms_off

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _code != null) _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  Uri _waLink() =>
      Uri.parse('https://wa.me/$_wa?text=${Uri.encodeComponent('Zumi sign-in code $_code — please sign me in')}');

  Future<void> _start() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final r = await context.read<AppState>().repo.startPhoneLogin('whatsapp');
      if (!mounted) return;
      if (r.waNumber == null) {
        showSnack(context, 'Sign-in by phone is not available yet. Please use your email.');
        return;
      }
      setState(() {
        _code = r.code;
        _secret = r.secret;
        _wa = r.waNumber;
        _startedAt = DateTime.now();
      });
      await launchUrl(_waLink(), mode: LaunchMode.externalApplication);
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    } on AppException catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _check({bool manual = false}) async {
    final code = _code, secret = _secret;
    if (_checking || code == null || secret == null) return;
    if (_startedAt != null && DateTime.now().difference(_startedAt!).inMinutes >= 10) {
      _poll?.cancel();
      setState(() => _problem = 'expired');
      return;
    }
    _checking = true;
    setState(() {});
    final repo = context.read<AppState>().repo;
    String status = 'waiting';
    try {
      status = await repo.phoneLoginStatus(code, secret);
    } catch (_) {/* ещё раз через 2 секунды */}
    if (!mounted) return;
    if (status == 'ok') {
      _poll?.cancel();
      try {
        await repo.finishPhoneLogin(code, secret);
        if (!mounted) return;
        showSnack(context, 'You are signed in');
        Navigator.of(context).popUntil((r) => r.isFirst);
      } on AppException catch (e) {
        if (mounted) {
          setState(() => _problem = 'expired');
          showSnack(context, e.message);
        }
      }
    } else if (status != 'waiting') {
      _poll?.cancel();
      setState(() => _problem = status);
    } else if (manual) {
      showSnack(context, 'Not received yet. Make sure you pressed Send in WhatsApp — it takes a few seconds.');
    }
    _checking = false;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    final desk = MediaQuery.sizeOf(context).width >= 700;
    final waOn = Features.waVerifyNumber != null;
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(padding: const EdgeInsets.fromLTRB(26, 10, 26, 40), children: [
              const Icon(ZI.whatsapp, size: 46, color: Color(0xFF25D366)),
              const SizedBox(height: 16),
              Text(code == null ? 'Sign in with WhatsApp' : 'Press Send in WhatsApp', style: zHeadline(context, size: 32)),
              const SizedBox(height: 10),
              Text(
                code == null
                    ? 'No password needed. Send us one WhatsApp message from the number confirmed on your Zumi '
                        'account — and you are in. Handy if you forgot your password or email.'
                    : 'WhatsApp opened with a ready message to Zumi. Send it from the number on your Zumi account, '
                        'then come back here.',
                style: const TextStyle(color: Zc.grey, fontSize: 15, height: 1.4),
              ),
              const SizedBox(height: 22),
              if (!waOn)
                const Text('Sign-in by phone is not available yet. Please use your email.',
                    style: TextStyle(color: Zc.orange, fontSize: 15))
              else if (code == null || _problem != null) ...[
                if (_problem != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: const Color(0xFFFDECEA), borderRadius: BorderRadius.circular(14)),
                    child: Text(
                      switch (_problem) {
                        'no_account' => 'No Zumi account has this number confirmed. Sign in with your email, '
                            'or create an account — then confirm your number in Profile.',
                        'sms_off' => 'Sign-in works with WhatsApp only. Please send the message in WhatsApp.',
                        _ => 'The code expired or was changed. Tap the button to get a new one and send the '
                            'ready message without editing it.',
                      },
                      style: const TextStyle(fontSize: 14, height: 1.4),
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: FilledButton.icon(
                    onPressed: _loading ? null : _start,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF25D366),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: _loading
                        ? const SizedBox(
                            width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                        : const Icon(ZI.whatsapp, size: 22),
                    label: Text(_problem == null ? 'Sign in with WhatsApp' : 'Try again',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Works only for numbers already confirmed on a Zumi account. Two SIMs? Send from the SIM '
                  'whose number is on your account.',
                  style: TextStyle(fontSize: 12.5, color: Zc.grey, height: 1.35),
                ),
              ] else ...[
                if (desk) ...[
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                          color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: Zc.lightGrey)),
                      child: Column(children: [
                        QrImageView(
                          data: _waLink().toString(),
                          size: 190,
                          eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Zc.green),
                          dataModuleStyle:
                              const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Zc.green),
                        ),
                        const SizedBox(height: 8),
                        const Text('On a computer? Point your phone camera here —\nWhatsApp opens with the ready message.',
                            textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Zc.grey, height: 1.35)),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: OutlinedButton.icon(
                    onPressed: () => launchUrl(_waLink(), mode: LaunchMode.externalApplication),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Zc.green, width: 1.4),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: const Icon(ZI.whatsapp, size: 20, color: Zc.green),
                    label: const Text('Open WhatsApp again',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Zc.green)),
                  ),
                ),
                const SizedBox(height: 18),
                const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: 10),
                  Text('Waiting for your message…', style: TextStyle(color: Zc.grey)),
                ]),
                Center(
                  child: TextButton(
                    onPressed: _checking ? null : () => _check(manual: true),
                    child: const Text("I've sent it — check now", style: TextStyle(color: Zc.green, fontSize: 15)),
                  ),
                ),
                if (_startedAt != null && DateTime.now().difference(_startedAt!).inSeconds >= 45)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Zc.greenTint, borderRadius: BorderRadius.circular(12)),
                    child: const Text(
                      'Taking longer than usual? Check that you pressed Send and have internet. '
                      'Or sign in with your email and password.',
                      style: TextStyle(fontSize: 13, height: 1.35),
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    'WhatsApp did not open? Send "Zumi sign-in code $code" to +$_wa on WhatsApp. '
                    'The code works for 10 minutes.',
                    style: const TextStyle(fontSize: 13, height: 1.35),
                  ),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
