import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../features.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/auth_fields.dart';
import '../widgets/signup_parts.dart';
import 'forgot_password_screen.dart';
import 'verify/phone_login_screen.dart';
import 'help/help_screen.dart';
import 'signup/signup_flow.dart';
import '../widgets/zicons.dart';

/// Вход / регистрация. При регистрации выбирается роль: собственник или агент.
/// Возвращает true через Navigator.pop, если пользователь вошёл.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, this.embedded = false, this.reason, this.startSignUp = false, this.initialRole, this.footer, this.initialName, this.initialAgency});

  /// true — экран встроен во вкладку (без кнопки «назад» и без pop)
  final bool embedded;
  final String? reason;

  /// Что показать под формой (например, ссылку «Agent? See what Zumi gives agents» на вкладке Post)
  final Widget? footer;

  /// ссылка со страницы «Zumi для агентов» (?signup=agent): сразу регистрация с нужной ролью
  final bool startSignUp;
  final String? initialRole;

  /// «Забрать профиль»: имя и агентство из приглашения — человеку не нужно вводить заново
  final String? initialName;
  final String? initialAgency;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  bool _signUp = false;
  bool _loading = false;
  bool _googleLoading = false;
  bool _facebookLoading = false;
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();

  /// Почта, на которую ушло письмо «подтвердите почту» — пока не null, показываем экран «Проверьте почту»
  /// (только если в Supabase ещё включено подтверждение почты до входа)
  String? _awaitingEmail;
  int _resendIn = 0; // секунд до повторной отправки
  Timer? _resendTimer;
  bool _resending = false;

  @override
  void initState() {
    super.initState();
    // пришли с кнопки «Написать», «Номер», «♥» и т.п. — сразу короткая регистрация
    _signUp = widget.startSignUp || widget.reason != null;
  }

  @override
  void dispose() {
    _resendTimer?.cancel();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _loading = true);
    try {
      await context.read<AppState>().repo.signIn(email: _email.text.trim(), password: _password.text);
      if (!mounted) return;
      if (!widget.embedded) Navigator.pop(context, true);
    } on AppException catch (e) {
      if (!mounted) return;
      if (e.code == 'CONFIRM_EMAIL') {
        _showCheckEmail(_email.text.trim(), justSent: false);
        return;
      }
      showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Вход через Google: страница уходит на Google и возвращается уже со входом.
  /// Новым людям после этого покажется экран «Finish setting up» (роль и согласие).
  Future<void> _google() async {
    setState(() => _googleLoading = true);
    try {
      await context.read<AppState>().repo.signInWithGoogle();
    } on AppException catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _googleLoading = false);
    }
  }

  Future<void> _facebook() async {
    setState(() => _facebookLoading = true);
    try {
      await context.read<AppState>().repo.signInWithFacebook();
    } on AppException catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _facebookLoading = false);
    }
  }

  void _showCheckEmail(String email, {required bool justSent}) {
    setState(() {
      _awaitingEmail = email;
      _signUp = false;
    });
    if (justSent) _startCooldown();
  }

  void _startCooldown() {
    _resendTimer?.cancel();
    setState(() => _resendIn = 60);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _resendIn--);
      if (_resendIn <= 0) t.cancel();
    });
  }

  Future<void> _resend() async {
    final email = _awaitingEmail;
    if (email == null) return;
    setState(() => _resending = true);
    try {
      await context.read<AppState>().repo.resendConfirmation(email);
      if (!mounted) return;
      _startCooldown();
      showSnack(context, 'Sent again. Check your inbox and Spam.');
    } on AppException catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  /// Экран «Проверьте почту»: что произошло, что сделать, повторная отправка и вход
  Widget _checkEmailView(String email) {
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
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(26, 32, 26, 120),
          children: [
            Center(
              child: Container(
                width: 84, height: 84,
                decoration: const BoxDecoration(color: Zc.orangeSoft, shape: BoxShape.circle),
                child: const Icon(ZI.envelope, size: 40, color: Zc.orange),
              ),
            ),
            const SizedBox(height: 22),
            Text('Check your email', textAlign: TextAlign.center, style: zHeadline(context, size: 32)),
            const SizedBox(height: 10),
            const Text('We sent a confirmation link to', textAlign: TextAlign.center,
                style: TextStyle(color: Zc.grey, fontSize: 15)),
            const SizedBox(height: 4),
            Text(email, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Zc.text)),
            const SizedBox(height: 26),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              decoration: BoxDecoration(color: Zc.white, borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Zc.lightGrey)),
              child: Column(children: [
                step('1', 'Open your email inbox.'),
                step('2', 'Find the email from Zumi. Not there? Check Spam or Promotions.'),
                step('3', 'Tap the link in the email — your account is then confirmed.'),
                step('4', 'Come back here and sign in.'),
              ]),
            ),
            const SizedBox(height: 26),
            PrimaryButton(
              label: "I've confirmed — Sign in",
              width: double.infinity,
              onPressed: () => setState(() {
                _awaitingEmail = null;
                _email.text = email;
              }),
            ),
            const SizedBox(height: 12),
            Center(
              child: TextButton(
                onPressed: (_resendIn > 0 || _resending) ? null : _resend,
                child: Text(
                  _resending
                      ? 'Sending…'
                      : _resendIn > 0 ? 'Resend the email in $_resendIn s' : "Didn't get it? Resend the email",
                  style: TextStyle(color: _resendIn > 0 ? Zc.grey : Zc.green, fontSize: 15),
                ),
              ),
            ),
            Center(
              child: TextButton(
                onPressed: () => setState(() {
                  _awaitingEmail = null;
                  _signUp = true;
                }),
                child: const Text('Wrong email? Change it', style: TextStyle(color: Zc.grey, fontSize: 14)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final awaiting = _awaitingEmail;
    if (awaiting != null) return _checkEmailView(awaiting);
    // 052: регистрация — по шагам, отдельным виджетом
    if (_signUp) {
      return SignupFlow(
        embedded: widget.embedded,
        reason: widget.reason,
        initialRole: widget.initialRole,
        initialName: widget.initialName,
        initialAgency: widget.initialAgency,
        footer: widget.footer,
        onSignIn: (email) => setState(() {
          if (email.isNotEmpty) _email.text = email;
          _signUp = false;
        }),
        onCheckEmail: (email) => _showCheckEmail(email, justSent: true),
      );
    }
    final demo = context.read<AppState>().repo.isDemo;
    context.select<AppState, String?>((_) => Features.waVerifyNumber); // кнопка WhatsApp — когда придут настройки
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Form(
              key: _form,
              child: AutofillGroup(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(26, 24, 26, 120),
                  children: [
                    const Align(alignment: Alignment.centerLeft, child: ZLogo(size: 52)),
                    const SizedBox(height: 20),
                    Text('Welcome back', style: zHeadline(context, size: 36)),
                    const SizedBox(height: 8),
                    Text(widget.reason ?? 'Sign in to post and chat.',
                        style: const TextStyle(color: Zc.grey, fontSize: 15)),
                    if (demo) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: Zc.orangeSoft, borderRadius: BorderRadius.circular(12)),
                        child: const Text(
                          'Demo mode: any email and a 6+ character password will work. Nothing is sent to a server. '
                          'Tip: an email with "agent" signs in as an agent, "admin" — as the Zumi owner, '
                          '"moderator" — as a moderator.',
                          style: TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                    const SizedBox(height: 26),
                    GoogleButton(loading: _googleLoading, onPressed: _google),
                    if (Features.facebookLogin) ...[
                      const SizedBox(height: 12),
                      FacebookButton(loading: _facebookLoading, onPressed: _facebook),
                    ],
                    // 050: вход без пароля — номер уже подтверждён на аккаунте
                    if (Features.waVerifyNumber != null) ...[
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              Navigator.push(context, MaterialPageRoute(builder: (_) => const PhoneLoginScreen())),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Color(0xFF25D366), width: 1.4),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
                          ),
                          icon: const Icon(ZI.whatsapp, size: 20, color: Color(0xFF1DA851)),
                          label: const Text('Sign in with WhatsApp — no password',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Zc.text)),
                        ),
                      ),
                    ],
                    const OrDivider(),
                    EmailField(controller: _email, label: 'Email'),
                    const SizedBox(height: 14),
                    PasswordField(controller: _password, label: 'Password', onSubmitted: _submit),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () async {
                          final ok = await Navigator.push<bool>(
                            context,
                            MaterialPageRoute(builder: (_) => ForgotPasswordScreen(email: _email.text.trim())),
                          );
                          if (ok == true && mounted && !widget.embedded) Navigator.pop(context, true);
                        },
                        child: const Text('Forgot password?', style: TextStyle(color: Zc.orange)),
                      ),
                    ),
                    const SizedBox(height: 20),
                    PrimaryButton(label: 'Sign in', loading: _loading, onPressed: _submit, width: double.infinity),
                    const SizedBox(height: 14),
                    Center(
                      child: TextButton(
                        onPressed: () => setState(() => _signUp = true),
                        child: const Text('New to Zumi? Create an account',
                            style: TextStyle(color: Zc.green, fontSize: 15, fontWeight: FontWeight.w600)),
                      ),
                    ),
                    // помощь доступна и без входа
                    Center(
                      child: TextButton.icon(
                        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HelpScreen())),
                        icon: const Icon(ZI.info, size: 18, color: Zc.grey),
                        label: const Text('Help & questions', style: TextStyle(color: Zc.grey)),
                      ),
                    ),
                    if (widget.footer != null) ...[const SizedBox(height: 10), widget.footer!],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
