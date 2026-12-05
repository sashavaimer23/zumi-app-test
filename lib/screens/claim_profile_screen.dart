import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../features.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/zicons.dart';
import 'auth_screen.dart';
import 'shell.dart';
import 'verify/phone_verify_screen.dart';

/// «Забрать профиль» (045): агент открыл ссылку zumihome.com/?claim=…
/// 0) страница-приветствие «Ваш профиль готов» → 1) почта + WhatsApp с номера из приглашения (051):
/// аккаунт создаётся, номер подтверждается и профиль забирается одним шагом, без письма.
/// Уже есть аккаунт — «Sign in», потом WhatsApp и «Take my profile».
/// Номер должен совпасть с номером из приглашения — это проверяет сервер.
class ClaimProfileScreen extends StatefulWidget {
  const ClaimProfileScreen({super.key, required this.token});
  final String token;

  @override
  State<ClaimProfileScreen> createState() => _ClaimProfileScreenState();
}

class _ClaimProfileScreenState extends State<ClaimProfileScreen> {
  late final Future<Map<String, dynamic>> _info = context.read<AppState>().repo.claimProfileInfo(widget.token).then((m) {
    // ссылка уже не работает — больше не открываем её при каждом запуске
    if (m['ok'] != true) context.read<AppState>().clearPendingClaim();
    return m;
  });
  bool _busy = false;
  String? _error;
  /// null — приветствие; 'signup' / 'signin' — форма
  String? _auth;

  Future<void> _verifyPhone(String hint) async {
    final app = context.read<AppState>();
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
          builder: (_) => PhoneVerifyScreen(
              whatsappOnly: true, reason: 'Confirm the phone number from your invite ($hint) with WhatsApp.')),
    );
    await app.repo.refreshUser();
    if (mounted) setState(() => _error = null);
  }

  Future<void> _claim(String hint) async {
    final app = context.read<AppState>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final n = await app.repo.claimProfile(widget.token);
      await app.clearPendingClaim();
      await app.repo.refreshUser();
      app.dataChanged();
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      Shell.of(context)?.go(4);
      showSnack(context, n == 1 ? 'Done! 1 listing is waiting for you to publish.' : 'Done! $n listings are waiting for you to publish.');
    } on AppException catch (e) {
      if (!mounted) return;
      if (e.code == 'PHONE_REQUIRED' || e.code == 'PHONE_VIA_WHATSAPP') {
        await _verifyPhone(hint);
      } else {
        setState(() => _error = e.code == 'PHONE_MISMATCH'
            ? 'Your confirmed number is different from the one in the invite ($hint). '
                'Confirm the number from the invite, or ask the Zumi team for a new link.'
            : e.message);
        if (e.code == 'INVITE_NOT_FOUND' || e.code == 'INVITE_EXPIRED') await app.clearPendingClaim();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: FutureBuilder<Map<String, dynamic>>(
          future: _info,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator(color: Zc.orange));
            }
            final i = snap.data ?? const {};
            if (snap.hasError || i['ok'] != true) {
              final reason = i['reason'];
              return EmptyState(
                icon: ZI.warning,
                title: reason == 'claimed'
                    ? 'This profile was already taken'
                    : reason == 'expired'
                        ? 'This link has expired'
                        : 'This link does not work',
                subtitle: reason == 'claimed'
                    ? 'If it was you, just sign in — your listings are in Profile → My listings.'
                    : 'Ask the Zumi team for a new link.',
              );
            }
            final name = (i['full_name'] as String?) ?? '';
            final agency = i['agency_name'] as String?;
            final drafts = (i['drafts'] as num?)?.toInt() ?? 0;
            final hint = (i['phone_hint'] as String?) ?? '';
            // шаг 0: приветствие — сначала «забрать профиль», потом регистрация
            if (!app.signedIn && _auth == null) {
              return _Welcome(
                name: name,
                agency: agency,
                drafts: drafts,
                hint: hint,
                onTake: () => setState(() => _auth = 'signup'),
                onSignIn: () => setState(() => _auth = 'signin'),
              );
            }
            // шаг 1: регистрация (или вход, если аккаунт уже есть)
            if (!app.signedIn) {
              return Column(children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => setState(() => _auth = null),
                    icon: const Icon(ZI.back, size: 18, color: Zc.green),
                    label: const Text('Back', style: TextStyle(color: Zc.green)),
                  ),
                ),
                Expanded(
                  child: _auth == 'signin'
                      ? const AuthScreen(embedded: true)
                      : _ClaimSignup(
                          token: widget.token,
                          name: name,
                          hint: hint,
                          drafts: drafts,
                          onSignIn: () => setState(() => _auth = 'signin'),
                        ),
                ),
              ]);
            }
            final phoneOk = app.user?.phoneVerified ?? false;
            return ListView(padding: const EdgeInsets.fromLTRB(26, 10, 26, 40), children: [
              const Icon(ZI.badge, size: 48, color: Zc.orange),
              const SizedBox(height: 16),
              Text('Your Zumi profile is ready', style: zHeadline(context, size: 32)),
              const SizedBox(height: 10),
              Text(
                '$name${agency == null ? '' : ' · $agency'}\n'
                'The Zumi team prepared ${drafts == 1 ? '1 listing' : '$drafts listings'} for you. '
                'Nothing is public yet — you check and publish them yourself.',
                style: const TextStyle(fontSize: 16, color: Zc.grey, height: 1.4),
              ),
              const SizedBox(height: 22),
              _Step(n: 1, done: true, text: 'Signed in as ${app.user?.email ?? app.user?.fullName ?? ''}'),
              _Step(
                n: 2,
                done: phoneOk,
                text: phoneOk ? 'Phone confirmed: ${app.user?.phone ?? ''}' : 'Confirm your phone $hint with WhatsApp',
                action: phoneOk ? null : ('Confirm phone', () => _verifyPhone(hint)),
              ),
              const _Step(n: 3, done: false, text: 'Take the profile and your listings'),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: Color(0xFFD64545), height: 1.35)),
              ],
              const SizedBox(height: 20),
              PrimaryButton(
                label: 'Take my profile',
                loading: _busy,
                onPressed: phoneOk ? () => _claim(hint) : () => _verifyPhone(hint),
              ),
              const SizedBox(height: 14),
              const Text(
                'The Zumi team never signs in to your account and does not know your password.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: Zc.grey),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.n, required this.done, required this.text, this.action});
  final int n;
  final bool done;
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: done ? Zc.green : Zc.chip, shape: BoxShape.circle),
            child: done
                ? const Icon(Icons.check, size: 18, color: Colors.white)
                : Text('$n', style: const TextStyle(color: Zc.green, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 15))),
          if (action != null) TextButton(onPressed: action!.$2, child: Text(action!.$1)),
        ]),
      );
}

/// Приветствие по ссылке-приглашению: что подготовлено и как забрать
class _Welcome extends StatelessWidget {
  const _Welcome({
    required this.name,
    required this.agency,
    required this.drafts,
    required this.hint,
    required this.onTake,
    required this.onSignIn,
  });
  final String name;
  final String? agency;
  final int drafts;
  final String hint;
  final VoidCallback onTake;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    final first = name.trim().split(RegExp(r'\s+')).first;
    Widget step(String n, String title, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: const BoxDecoration(color: Zc.greenTint, shape: BoxShape.circle),
              child: Text(n, style: const TextStyle(color: Zc.green, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Zc.text)),
                Text(text, style: const TextStyle(fontSize: 13.5, color: Zc.grey, height: 1.35)),
              ]),
            ),
          ]),
        );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 40), children: [
          Text('Hi $first!', style: const TextStyle(fontSize: 17, color: Zc.orange, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('Your Zumi profile is ready', style: zHeadline(context, size: 34)),
          const SizedBox(height: 18),
          // карточка профиля
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Zc.chip),
            ),
            child: Row(children: [
              ZAvatar(name: name, size: 56),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  if ((agency ?? '').isNotEmpty) Text(agency!, style: const TextStyle(color: Zc.text)),
                  const SizedBox(height: 2),
                  Text('Agent · $hint', style: const TextStyle(fontSize: 13, color: Zc.grey)),
                ]),
              ),
            ]),
          ),
          if (drafts > 0) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(18)),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(ZI.houseCheck, color: Zc.orange, size: 26),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(drafts == 1 ? '1 listing is waiting for you' : '$drafts listings are waiting for you',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Zc.green)),
                    const SizedBox(height: 4),
                    const Text(
                      'The Zumi team added them from the details you sent. Nobody sees them until you check '
                      'and publish them yourself.',
                      style: TextStyle(fontSize: 13.5, height: 1.4),
                    ),
                  ]),
                ),
              ]),
            ),
          ],
          const SizedBox(height: 22),
          const Text('How to take it — about 1 minute',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Zc.green)),
          const SizedBox(height: 12),
          step('1', 'Enter your email', 'Your name is already filled in. No password needed.'),
          step('2', 'Send one WhatsApp message from $hint', 'Your number is confirmed by itself — it is free.'),
          step('3', 'Your profile opens', drafts > 0 ? 'Check your listings and tap Publish.' : 'And start posting.'),
          const SizedBox(height: 10),
          PrimaryButton(label: 'Take my profile', width: double.infinity, onPressed: onTake),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: onSignIn,
              child: const Text('I already have a Zumi account — sign in', style: TextStyle(color: Zc.green)),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'The Zumi team never signs in to your account and does not know your password.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: Zc.grey),
          ),
        ]),
      ),
    );
  }
}

/// 051: «забрать профиль» одним шагом — почта + WhatsApp с номера из приглашения
class _ClaimSignup extends StatefulWidget {
  const _ClaimSignup({
    required this.token,
    required this.name,
    required this.hint,
    required this.drafts,
    required this.onSignIn,
  });
  final String token;
  final String name;
  final String hint;
  final int drafts;
  final VoidCallback onSignIn;

  @override
  State<_ClaimSignup> createState() => _ClaimSignupState();
}

class _ClaimSignupState extends State<_ClaimSignup> with WidgetsBindingObserver {
  late final _name = TextEditingController(text: widget.name);
  final _email = TextEditingController();
  bool _agree = false;
  bool _loading = false;
  String? _code, _secret, _wa;
  DateTime? _startedAt;
  Timer? _poll;
  bool _checking = false;
  String? _error;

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
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Uri _waLink() =>
      Uri.parse('https://wa.me/$_wa?text=${Uri.encodeComponent('Zumi code $_code — please confirm my number')}');

  Future<void> _start() async {
    final email = _email.text.trim();
    if (!RegExp(r'^\S+@\S+\.\S+$').hasMatch(email)) {
      setState(() => _error = 'Please enter your email.');
      return;
    }
    if (!_agree) {
      setState(() => _error = 'Please accept the Terms and Privacy Policy.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await context.read<AppState>().repo.startPhoneLogin('whatsapp', purpose: 'claim');
      if (!mounted) return;
      if (r.waNumber == null) {
        setState(() => _error = 'WhatsApp confirmation is not available yet. Please try again later.');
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
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _check({bool manual = false}) async {
    final code = _code, secret = _secret;
    if (_checking || code == null || secret == null) return;
    _checking = true;
    final app = context.read<AppState>();
    String status = 'waiting';
    try {
      status = await app.repo.phoneLoginStatus(code, secret);
    } catch (_) {/* ещё раз через 2 секунды */}
    if (!mounted) return;
    if (status == 'phone_ok') {
      _poll?.cancel();
      setState(() => _loading = true);
      try {
        final n = await app.repo.claimSignup(
            token: widget.token, code: code, secret: secret, email: _email.text.trim(), fullName: _name.text.trim());
        await app.clearPendingClaim();
        await app.repo.refreshUser();
        app.dataChanged();
        if (!mounted) return;
        Navigator.of(context).popUntil((r) => r.isFirst);
        Shell.of(context)?.go(4);
        showSnack(context, n == 1 ? 'Welcome! 1 listing is waiting for you to publish.' : 'Welcome! $n listings are waiting for you to publish.');
      } on AppException catch (e) {
        if (!mounted) return;
        setState(() {
          _code = null;
          _error = e.message;
        });
        if (e.code == 'email_exists') widget.onSignIn();
      } finally {
        if (mounted) setState(() => _loading = false);
      }
    } else if (status == 'expired' || status == 'sms_off') {
      _poll?.cancel();
      setState(() {
        _code = null;
        _error = 'The code did not work or expired. Tap the button again and send the message without editing it.';
      });
    } else if (manual) {
      showSnack(context, 'Not received yet. Make sure you pressed Send in WhatsApp — it takes a few seconds.');
    } else {
      setState(() {}); // подсказка через 45 секунд
    }
    _checking = false;
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _code != null;
    final desk = MediaQuery.sizeOf(context).width >= 700;
    final slow = _startedAt != null && DateTime.now().difference(_startedAt!).inSeconds >= 45;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(padding: const EdgeInsets.fromLTRB(24, 4, 24, 40), children: [
          Text(waiting ? 'Press Send in WhatsApp' : 'Take your profile', style: zHeadline(context, size: 32)),
          const SizedBox(height: 8),
          Text(
            waiting
                ? 'WhatsApp opened with a ready message to Zumi. Send it from ${widget.hint} and come back here — '
                    'your profile opens by itself.'
                : 'Your email, then one WhatsApp message from ${widget.hint}. No password and no email to wait for.',
            style: const TextStyle(fontSize: 15, color: Zc.grey, height: 1.4),
          ),
          const SizedBox(height: 22),
          if (!waiting) ...[
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Your name'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              decoration: const InputDecoration(
                  labelText: 'Your email', helperText: 'For messages from clients. You confirm it later in Profile.'),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              value: _agree,
              onChanged: (v) => setState(() => _agree = v ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              activeColor: Zc.green,
              title: const Text(
                'I agree to the Terms and Privacy Policy, including storing my data outside Zambia.',
                style: TextStyle(fontSize: 13.5, height: 1.35),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(_error!, style: const TextStyle(color: Color(0xFFD64545), height: 1.35)),
            ],
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              height: 54,
              child: FilledButton.icon(
                onPressed: _loading || Features.waVerifyNumber == null ? null : _start,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF25D366),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: _loading
                    ? const SizedBox(
                        width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                    : const Icon(ZI.whatsapp, size: 22),
                label: const Text('Confirm with WhatsApp', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 10),
            Text('Send from ${widget.hint} — the number from your invite. Two SIMs? Use that SIM.',
                style: const TextStyle(fontSize: 12.5, color: Zc.grey, height: 1.35)),
            const SizedBox(height: 14),
            Center(
              child: TextButton(
                onPressed: widget.onSignIn,
                child: const Text('I already have a Zumi account — sign in', style: TextStyle(color: Zc.green)),
              ),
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
                      dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Zc.green),
                    ),
                    const SizedBox(height: 8),
                    const Text('On a computer? Point your phone camera here —\nWhatsApp opens with the ready message.',
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Zc.grey, height: 1.35)),
                  ]),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (_loading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: Column(children: [
                    CircularProgressIndicator(color: Zc.orange),
                    SizedBox(height: 10),
                    Text('Number confirmed ✓ Setting up your profile…', style: TextStyle(color: Zc.green)),
                  ]),
                ),
              )
            else ...[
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
                  onPressed: () => _check(manual: true),
                  child: const Text("I've sent it — check now", style: TextStyle(color: Zc.green, fontSize: 15)),
                ),
              ),
              if (slow)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Zc.greenTint, borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    'Taking longer than usual? Check that you sent it from ${widget.hint} and have internet.',
                    style: const TextStyle(fontSize: 13, height: 1.35),
                  ),
                ),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(12)),
                child: Text('WhatsApp did not open? Send "Zumi code $_code" to +$_wa on WhatsApp. '
                    'The code works for 15 minutes.', style: const TextStyle(fontSize: 13, height: 1.35)),
              ),
              Center(
                child: TextButton(
                  onPressed: () => setState(() {
                    _poll?.cancel();
                    _code = null;
                  }),
                  child: const Text('Back', style: TextStyle(color: Zc.grey)),
                ),
              ),
            ],
          ],
        ]),
      ),
    );
  }
}
