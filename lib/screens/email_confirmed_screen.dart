import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/zicons.dart';
import 'claim_profile_screen.dart';
import 'verify/phone_verify_screen.dart';

/// Страница «Email confirmed» — сюда ведёт ссылка из письма:
///  • ?verify_email=<токен> — наше письмо «Confirm your email» (051);
///  • ?email_confirmed=1 — письмо Supabase при регистрации по почте.
/// После — понятный следующий шаг, а не просто главная.
class EmailConfirmedScreen extends StatefulWidget {
  const EmailConfirmedScreen({super.key, this.token});
  final String? token;

  @override
  State<EmailConfirmedScreen> createState() => _EmailConfirmedScreenState();
}

class _EmailConfirmedScreenState extends State<EmailConfirmedScreen> {
  late final Future<String> _result = _run();

  Future<String> _run() async {
    final app = context.read<AppState>();
    final t = widget.token;
    final r = t == null ? 'ok' : await app.repo.confirmEmailCheck(t);
    try {
      await app.repo.refreshUser();
    } catch (_) {}
    return r;
  }

  void _continue() {
    final app = context.read<AppState>();
    final claim = app.pendingClaim;
    Navigator.of(context).pop();
    if (claim != null) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => ClaimProfileScreen(token: claim)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final u = app.user;
    final needPhone = u != null && !u.phoneVerified && !(u.isSeeker);
    return Scaffold(
      appBar: AppBar(automaticallyImplyLeading: false),
      body: SafeArea(
        child: FutureBuilder<String>(
          future: _result,
          builder: (context, snap) {
            if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: Zc.orange));
            final ok = snap.data == 'ok';
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(28), children: [
                  Center(
                    child: Container(
                      width: 84,
                      height: 84,
                      decoration: BoxDecoration(color: ok ? Zc.greenTint : Zc.orangeSoft, shape: BoxShape.circle),
                      child: Icon(ok ? Icons.check_rounded : ZI.warning, size: 46, color: ok ? Zc.green : Zc.orange),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(ok ? 'Email confirmed' : (snap.data == 'expired' ? 'This link has expired' : 'This link does not work'),
                      textAlign: TextAlign.center, style: zHeadline(context, size: 32)),
                  const SizedBox(height: 10),
                  Text(
                    ok
                        ? 'Thank you! We will now email you about new messages from clients and important updates '
                            'on your listings.'
                        : 'Open Zumi → Profile and tap "Send a new link" — it takes a second.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 15.5, color: Zc.grey, height: 1.45),
                  ),
                  const SizedBox(height: 28),
                  if (ok && needPhone && app.pendingClaim == null) ...[
                    PrimaryButton(
                      label: 'Next: confirm your phone',
                      width: double.infinity,
                      onPressed: () async {
                        Navigator.of(context).pop();
                        await Navigator.push(context, MaterialPageRoute(builder: (_) => const PhoneVerifyScreen()));
                      },
                    ),
                    const SizedBox(height: 10),
                    Center(
                      child: TextButton(
                        onPressed: _continue,
                        child: const Text('Later', style: TextStyle(color: Zc.grey)),
                      ),
                    ),
                  ] else
                    PrimaryButton(label: 'Continue', width: double.infinity, onPressed: _continue),
                ]),
              ),
            );
          },
        ),
      ),
    );
  }
}
