import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../features.dart';
import '../../models/models.dart';
import '../../state/app_state.dart';
import '../../theme.dart';
import '../../widgets/auth_fields.dart';
import '../../widgets/common.dart';
import '../../widgets/signup_parts.dart';
import '../../widgets/zicons.dart';
import '../help/help_screen.dart';
import '../shell.dart';
import '../verify/phone_verify_screen.dart';

/// 052: регистрация по шагам на одной странице.
///   1. Кто вы (ищу жильё / хозяин / агент / агентство)
///   2. Аккаунт: имя + почта + пароль (или Google) — либо для хозяев и агентов «через WhatsApp без пароля»
///   3. (хозяева и агенты с паролем) подтвердить номер — следующим экраном, можно «позже»
///   → «Готово» и понятный следующий шаг.
/// Почту ждать не нужно: человек сразу входит, подтверждает потом (письмо уже отправлено).
class SignupFlow extends StatefulWidget {
  const SignupFlow({
    super.key,
    required this.embedded,
    required this.onSignIn,
    required this.onCheckEmail,
    this.reason,
    this.initialRole,
    this.initialName,
    this.initialAgency,
    this.footer,
  });

  final bool embedded;
  final String? reason;
  final String? initialRole;
  final String? initialName;
  final String? initialAgency;
  final Widget? footer;

  /// «Уже есть аккаунт» → форма входа (с введённой почтой)
  final ValueChanged<String> onSignIn;

  /// Supabase ещё требует подтвердить почту до входа → старый экран «Check your email»
  final ValueChanged<String> onCheckEmail;

  @override
  State<SignupFlow> createState() => _SignupFlowState();
}

class _SignupFlowState extends State<SignupFlow> with WidgetsBindingObserver {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName?.trim() ?? '');
  late final _agency = TextEditingController(text: widget.initialAgency?.trim() ?? '');
  final _email = TextEditingController();
  final _password = TextEditingController();

  int _step = 0; // 0 — кто вы, 1 — аккаунт
  String _role = 'seeker';
  bool _rolePicked = false; // шаг 1: пока ничего не выбрано — ни одна карточка не подсвечена
  bool _wa = true; // хозяева и агенты: через WhatsApp без пароля (если WhatsApp подключён)
  bool _agree = false;
  bool _marketing = false;
  bool _loading = false;
  bool _googleLoading = false;
  String? _error;

  // ожидание сообщения в WhatsApp
  String? _code, _secret, _waNumber;
  DateTime? _startedAt;
  Timer? _poll;
  bool _checking = false;

  bool get _seeker => _role == 'seeker';
  bool get _waAvailable => Features.waVerifyNumber != null && !context.read<AppState>().repo.isDemo;
  bool get _waMode => !_seeker && _wa && _waAvailable;
  int get _total => (_seeker || _waMode) ? 2 : 3;

  void _track(String kind) => context.read<AppState>().repo.trackClick(kind);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    const roles = ['seeker', 'owner', 'agent', 'agency'];
    if (roles.contains(widget.initialRole)) {
      _role = widget.initialRole!;
      _rolePicked = true;
      _step = 1; // роль уже понятна (ссылка «для агентов», «разместить объявление»)
    } else if (widget.reason != null) {
      _step = 1; // пришли с кнопки «Написать» и т.п. — почти всегда ищут жильё; роль можно сменить
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _track('app_signup_open');
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _code != null) _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    for (final c in [_name, _agency, _email, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  void _pickRole(String r) {
    setState(() {
      _role = r;
      _rolePicked = true;
      _error = null;
    });
    _track('app_signup_role');
    Future.delayed(const Duration(milliseconds: 180), () {
      if (mounted) setState(() => _step = 1);
    });
  }

  void _fail(String message) {
    setState(() => _error = message);
    _track('app_signup_error');
  }

  bool _checkFields() {
    final okForm = _form.currentState?.validate() ?? false;
    if (!okForm) {
      _fail('Please check the fields marked in red.');
      return false;
    }
    if (!_agree) {
      _fail('Please tick the box to agree to the Terms and Privacy Policy.');
      return false;
    }
    return true;
  }

  // ---------- почта + пароль ----------
  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_checkFields()) return;
    _track('app_signup_submit');
    setState(() => _loading = true);
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    try {
      await app.repo.signUp(
        email: _email.text.trim(),
        password: _password.text,
        fullName: _name.text.trim(),
        phone: '',
        role: _role,
        termsAccepted: true,
        marketing: _marketing,
        agencyName: _role == 'agency' ? _agency.text.trim() : null,
      );
      _afterAccount(app, nav, phoneDone: false, sendEmail: true);
    } on AppException catch (e) {
      if (!mounted) return;
      if (e.code == 'CONFIRM_EMAIL') {
        _track('app_signup_done');
        widget.onCheckEmail(_email.text.trim());
        return;
      }
      if (e.code == 'EMAIL_EXISTS') {
        showSnack(context, e.message);
        widget.onSignIn(_email.text.trim());
        return;
      }
      _fail(e.message);
    } catch (e) {
      if (mounted) _fail('$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _google() async {
    _track('app_signup_google');
    setState(() => _googleLoading = true);
    try {
      await context.read<AppState>().repo.signInWithGoogle();
    } on AppException catch (e) {
      if (mounted) _fail(e.message);
    } catch (e) {
      if (mounted) _fail('$e');
    } finally {
      if (mounted) setState(() => _googleLoading = false);
    }
  }

  // ---------- через WhatsApp без пароля ----------
  Uri _waLink() =>
      Uri.parse('https://wa.me/$_waNumber?text=${Uri.encodeComponent('Zumi code $_code — please confirm my number')}');

  Future<void> _startWa() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_checkFields()) return;
    _track('app_signup_wa_start');
    setState(() => _loading = true);
    try {
      final r = await context.read<AppState>().repo.startPhoneLogin('whatsapp', purpose: 'signup');
      if (!mounted) return;
      if (r.waNumber == null) {
        setState(() => _wa = false);
        _fail('WhatsApp sign-up is not available right now — please use email and password.');
        return;
      }
      setState(() {
        _code = r.code;
        _secret = r.secret;
        _waNumber = r.waNumber;
        _startedAt = DateTime.now();
      });
      await launchUrl(_waLink(), mode: LaunchMode.externalApplication);
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    } on AppException catch (e) {
      if (mounted) _fail(e.message);
    } catch (e) {
      if (mounted) _fail('$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _check({bool manual = false}) async {
    final code = _code, secret = _secret;
    if (_checking || code == null || secret == null) return;
    _checking = true;
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    String status = 'waiting';
    try {
      status = await app.repo.phoneLoginStatus(code, secret);
    } catch (_) {/* ещё раз через 2 секунды */}
    if (!mounted) {
      _checking = false;
      return;
    }
    if (status == 'phone_ok') {
      _poll?.cancel();
      setState(() => _loading = true);
      try {
        final existing = await app.repo.phoneSignup(
          code: code,
          secret: secret,
          email: _email.text.trim(),
          fullName: _name.text.trim(),
          role: _role,
          agencyName: _role == 'agency' ? _agency.text.trim() : null,
          marketing: _marketing,
        );
        await app.repo.refreshUser();
        app.dataChanged();
        _afterAccount(app, nav, phoneDone: true, sendEmail: !existing, existing: existing);
      } on AppException catch (e) {
        if (!mounted) return;
        setState(() => _code = null);
        if (e.code == 'email_exists') {
          showSnack(context, e.message);
          widget.onSignIn(_email.text.trim());
          return;
        }
        _fail(e.message);
      } finally {
        if (mounted) setState(() => _loading = false);
      }
    } else if (status == 'expired' || status == 'sms_off') {
      _poll?.cancel();
      setState(() => _code = null);
      _fail('The code did not work or expired. Tap the button again and send the message without editing it.');
    } else if (manual) {
      showSnack(context, 'Not received yet. Make sure you pressed Send in WhatsApp — it takes a few seconds.');
    } else {
      setState(() {}); // подсказка через 45 секунд
    }
    _checking = false;
  }

  // ---------- аккаунт готов ----------
  void _afterAccount(AppState app, NavigatorState nav,
      {required bool phoneDone, required bool sendEmail, bool existing = false}) {
    app.repo.trackClick('app_signup_done');
    if (phoneDone) app.repo.trackClick('app_signup_phone_ok');
    // письмо «подтвердите почту» — сразу, чтобы человек мог нажать, когда удобно (ждать не нужно)
    if (sendEmail) {
      () async {
        try {
          final c = await app.repo.myEmailCheck();
          if (c.pending) await app.repo.sendEmailCheck();
        } catch (_) {/* можно отправить потом из профиля */}
      }();
    }
    if (!widget.embedded) nav.pop(true);
    if (existing) {
      showSnack(nav.context, 'This number already has a Zumi account — you are signed in to it.');
    }
    // пришли с действия («Написать», «Разместить»): продолжаем его; хозяевам и агентам — номер
    if (widget.reason != null) {
      if (!_seeker && !phoneDone) {
        nav.push(MaterialPageRoute(builder: (_) => const PhoneVerifyScreen(afterSignup: true)));
      }
      return;
    }
    nav.push(MaterialPageRoute(
        builder: (_) => SignupNextScreen(role: _role, askPhone: !_seeker && !phoneDone, existing: existing)));
  }

  // ---------- вид ----------
  Widget _progress() {
    final step = _step + 1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          for (var i = 1; i <= _total; i++) ...[
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: 5,
                decoration: BoxDecoration(
                    color: i <= step ? Zc.orange : Zc.lightGrey, borderRadius: BorderRadius.circular(3)),
              ),
            ),
            if (i < _total) const SizedBox(width: 6),
          ],
        ]),
        const SizedBox(height: 8),
        Text('Step $step of $_total', style: const TextStyle(fontSize: 13, color: Zc.grey)),
      ]),
    );
  }

  Widget _signInLink() => Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
        const Text('Already have an account? ', style: TextStyle(fontSize: 15, color: Zc.text)),
        InkWell(
          onTap: () => widget.onSignIn(_email.text.trim()),
          child: const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text('Sign in',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Zc.orange,
                    decoration: TextDecoration.underline,
                    decorationColor: Zc.orange)),
          ),
        ),
      ]);

  static const _roleNames = {
    'seeker': 'Looking for a home',
    'owner': 'Owner',
    'agent': 'Agent',
    'agency': 'Agency',
  };

  Widget _roleStep() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _progress(),
        Text('Who are you?', style: zHeadline(context, size: 34)),
        const SizedBox(height: 6),
        const Text('So Zumi shows you the right things. You can change it later.',
            style: TextStyle(color: Zc.grey, fontSize: 15)),
        const SizedBox(height: 8),
        _signInLink(),
        const SizedBox(height: 18),
        RolePicker(value: _rolePicked ? _role : '', onChanged: _pickRole),
      ]);

  Widget _modeSwitch() {
    Widget pill(bool wa, String title, String sub) {
      final on = _wa == wa;
      return Expanded(
        child: GestureDetector(
          onTap: () => setState(() {
            _wa = wa;
            _error = null;
          }),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: on ? Zc.orangeSoft : Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: on ? Zc.orange : Zc.lightGrey, width: on ? 1.6 : 1),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(wa ? ZI.whatsapp : ZI.envelope, size: 18, color: wa ? const Color(0xFF1DA851) : Zc.green),
                const SizedBox(width: 6),
                Flexible(
                    child: Text(title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: Zc.text))),
              ]),
              const SizedBox(height: 3),
              Text(sub, style: const TextStyle(fontSize: 12, color: Zc.grey, height: 1.3)),
            ]),
          ),
        ),
      );
    }

    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      pill(true, 'WhatsApp', 'No password. Your number is confirmed at once.'),
      const SizedBox(width: 10),
      pill(false, 'Email & password', 'Confirm your number after.'),
    ]);
  }

  Widget _accountStep() {
    final waMode = _waMode;
    return Form(
      key: _form,
      child: AutofillGroup(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _progress(),
          Text('Create your account', style: zHeadline(context, size: 34)),
          if (widget.reason != null) ...[
            const SizedBox(height: 6),
            Text(widget.reason!, style: const TextStyle(color: Zc.grey, fontSize: 15)),
          ],
          const SizedBox(height: 8),
          // кто вы — можно сменить, не теряя введённое
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, children: [
            Text('Signing up as: ${_roleNames[_role]}', style: const TextStyle(fontSize: 15, color: Zc.text)),
            InkWell(
              onTap: () => setState(() {
                _step = 0;
                _error = null;
              }),
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text('Change',
                    style: TextStyle(fontSize: 15, color: Zc.orange, decoration: TextDecoration.underline,
                        decorationColor: Zc.orange)),
              ),
            ),
          ]),
          _signInLink(),
          const SizedBox(height: 16),
          if (!_seeker && _waAvailable) ...[
            _modeSwitch(),
            const SizedBox(height: 18),
          ],
          if (!waMode) ...[
            GoogleButton(loading: _googleLoading, onPressed: _google),
            const OrDivider(),
          ],
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.name],
            decoration: const InputDecoration(labelText: 'Your name'),
            validator: (v) => (v ?? '').trim().length < 2 ? 'Enter your name' : null,
          ),
          const SizedBox(height: 14),
          if (_role == 'agency') ...[
            TextFormField(
              controller: _agency,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.organizationName],
              decoration: const InputDecoration(labelText: 'Agency name', hintText: 'e.g. Copper Homes Realty'),
              validator: (v) => (v ?? '').trim().length < 2 ? 'Enter the agency name' : null,
            ),
            const SizedBox(height: 14),
          ],
          EmailField(
            controller: _email,
            label: 'Email',
            helper: 'No need to wait for an email — you can confirm it later.',
          ),
          if (!waMode) ...[
            const SizedBox(height: 14),
            PasswordField(controller: _password, newPassword: true, label: 'Password', onSubmitted: _submit),
          ],
          const SizedBox(height: 18),
          AgreeAllCheck(value: _agree, onChanged: (v) => setState(() => _agree = v)),
          const SizedBox(height: 10),
          MarketingCheck(value: _marketing, onChanged: (v) => setState(() => _marketing = v)),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xFFFDECEA), borderRadius: BorderRadius.circular(12)),
              child: Text(_error!, style: const TextStyle(color: Color(0xFFB3261E), height: 1.35)),
            ),
          ],
          const SizedBox(height: 20),
          if (waMode) ...[
            SizedBox(
              height: 54,
              child: FilledButton.icon(
                onPressed: _loading ? null : _startWa,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF25D366),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: _loading
                    ? const SizedBox(
                        width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                    : const Icon(ZI.whatsapp, size: 22),
                label: const Text('Sign up with WhatsApp', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'WhatsApp opens with a ready message — just press Send from the number clients will call you on. '
              'Two SIMs? Use that SIM.',
              style: TextStyle(fontSize: 12.5, color: Zc.grey, height: 1.35),
            ),
          ] else
            PrimaryButton(
                label: 'Create account', loading: _loading, onPressed: _submit, width: double.infinity),
          const SizedBox(height: 10),
          Center(
            child: TextButton.icon(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HelpScreen())),
              icon: const Icon(ZI.info, size: 18, color: Zc.grey),
              label: const Text('Help & questions', style: TextStyle(color: Zc.grey)),
            ),
          ),
          if (widget.footer != null) ...[const SizedBox(height: 6), widget.footer!],
        ]),
      ),
    );
  }

  Widget _waitView() {
    final desk = MediaQuery.sizeOf(context).width >= 700;
    final slow = _startedAt != null && DateTime.now().difference(_startedAt!).inSeconds >= 45;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _progress(),
      Text('Press Send in WhatsApp', style: zHeadline(context, size: 32)),
      const SizedBox(height: 8),
      const Text(
        'WhatsApp opened with a ready message to Zumi. Send it and come back here — your account opens by itself.',
        style: TextStyle(fontSize: 15, color: Zc.grey, height: 1.4),
      ),
      const SizedBox(height: 20),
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
        const Padding(
          padding: EdgeInsets.all(12),
          child: Column(children: [
            CircularProgressIndicator(color: Zc.orange),
            SizedBox(height: 10),
            Text('Number confirmed ✓ Creating your account…', style: TextStyle(color: Zc.green)),
          ]),
        )
      else ...[
        SizedBox(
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
            child: const Text(
              'Taking longer than usual? Check that you pressed Send in WhatsApp and have internet. '
              'Or go back and sign up with email and password.',
              style: TextStyle(fontSize: 13, height: 1.35),
            ),
          ),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(12)),
          child: Text('WhatsApp did not open? Send "Zumi code $_code" to +$_waNumber on WhatsApp. '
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
    ]);
  }

  @override
  Widget build(BuildContext context) {
    // настройки (номер WhatsApp Zumi) приходят с сервера чуть позже — перестроиться, когда придут
    context.select<AppState, String?>((_) => Features.waVerifyNumber);
    final Widget body = _code != null ? _waitView() : (_step == 0 ? _roleStep() : _accountStep());
    return Scaffold(
      appBar: widget.embedded && _step == 0
          ? null
          : AppBar(
              leading: _step == 1 && _code == null
                  ? IconButton(
                      tooltip: 'Back',
                      icon: const Icon(ZI.back),
                      onPressed: () => setState(() {
                        _step = 0;
                        _error = null;
                      }),
                    )
                  : null,
              automaticallyImplyLeading: !widget.embedded,
            ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 120),
              children: [
                if (_step == 0 && widget.embedded) ...[
                  const Align(alignment: Alignment.centerLeft, child: ZLogo(size: 48)),
                  const SizedBox(height: 18),
                ],
                body,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// После создания аккаунта: (хозяевам и агентам) подтвердить номер → «Готово» и следующий шаг
class SignupNextScreen extends StatefulWidget {
  const SignupNextScreen({super.key, required this.role, required this.askPhone, this.existing = false});
  final String role;
  final bool askPhone;
  final bool existing;

  @override
  State<SignupNextScreen> createState() => _SignupNextScreenState();
}

class _SignupNextScreenState extends State<SignupNextScreen> {
  late bool _phoneStep = widget.askPhone;
  late final Future<({bool pending, String? email})> _email = context.read<AppState>().repo.myEmailCheck();

  void _phoneDone(bool ok) {
    context.read<AppState>().repo.trackClick(ok ? 'app_signup_phone_ok' : 'app_signup_phone_skip');
    setState(() => _phoneStep = false);
  }

  void _go(int tab) {
    final shell = Shell.current ?? Shell.of(context);
    Navigator.of(context).popUntil((r) => r.isFirst);
    shell?.go(tab);
  }

  Widget _row(bool done, String title, String? sub, {Widget? action}) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(color: done ? Zc.greenTint : Zc.orangeSoft, shape: BoxShape.circle),
            child: Icon(done ? Icons.check_rounded : Icons.more_horiz_rounded,
                size: 18, color: done ? Zc.green : Zc.orange),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Zc.text)),
              if (sub != null) ...[
                const SizedBox(height: 2),
                Text(sub, style: const TextStyle(fontSize: 13.5, color: Zc.grey, height: 1.35)),
              ],
              if (action != null) action,
            ]),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    if (_phoneStep) {
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: const Text('Step 3 of 3', style: TextStyle(fontSize: 15, color: Zc.grey)),
          actions: [
            TextButton(
              onPressed: () => _phoneDone(false),
              child: const Text('Later', style: TextStyle(color: Zc.grey, fontSize: 15)),
            ),
          ],
        ),
        body: PhoneVerifyScreen(
          afterSignup: true,
          reason: 'Last step: confirm the number clients will call you on. One WhatsApp message — and you can publish.',
          onDone: _phoneDone,
        ),
      );
    }
    final u = context.watch<AppState>().user;
    final first = (u?.fullName ?? '').trim().split(' ').first;
    final seeker = widget.role == 'seeker';
    final phoneOk = u?.phoneVerified ?? false;
    return Scaffold(
      appBar: AppBar(automaticallyImplyLeading: false),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(padding: const EdgeInsets.fromLTRB(26, 8, 26, 40), children: [
              Center(
                child: Container(
                  width: 84,
                  height: 84,
                  decoration: const BoxDecoration(color: Zc.greenTint, shape: BoxShape.circle),
                  child: const Icon(Icons.check_rounded, size: 48, color: Zc.green),
                ),
              ),
              const SizedBox(height: 20),
              Text(first.isEmpty ? "You're all set!" : "You're all set, $first!",
                  textAlign: TextAlign.center, style: zHeadline(context, size: 32)),
              const SizedBox(height: 8),
              Text(
                seeker
                    ? 'Save homes you like, chat with owners and agents, and get alerts for new listings.'
                    : 'Your account is ready. Post your first listing — it goes live in search straight away.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15, color: Zc.grey, height: 1.4),
              ),
              const SizedBox(height: 26),
              _row(true, widget.existing ? 'Signed in to your account' : 'Account created', null),
              if (!seeker)
                _row(
                  phoneOk,
                  phoneOk ? 'Phone number confirmed' : 'Phone number — not confirmed yet',
                  phoneOk ? null : 'You need it to publish a listing. One WhatsApp message.',
                  action: phoneOk
                      ? null
                      : Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                            style: TextButton.styleFrom(padding: EdgeInsets.zero),
                            onPressed: () => setState(() => _phoneStep = true),
                            child: const Text('Confirm now',
                                style: TextStyle(color: Zc.orange, fontWeight: FontWeight.w700)),
                          ),
                        ),
                ),
              FutureBuilder<({bool pending, String? email})>(
                future: _email,
                builder: (context, snap) {
                  final d = snap.data;
                  if (d == null) return const SizedBox.shrink();
                  return d.pending
                      ? _row(false, 'Email — confirm when convenient',
                          'We sent a link to ${d.email ?? 'your email'}. Not there? Check Spam — or send it again from Profile.')
                      : _row(true, 'Email confirmed', null);
                },
              ),
              const SizedBox(height: 18),
              PrimaryButton(
                label: seeker ? 'Start searching' : 'Post my first listing',
                width: double.infinity,
                onPressed: () => _go(seeker ? 0 : 2),
              ),
              const SizedBox(height: 8),
              Center(
                child: TextButton(
                  onPressed: () => _go(4),
                  child: const Text('Go to my profile', style: TextStyle(color: Zc.green, fontSize: 15)),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
