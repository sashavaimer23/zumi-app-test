import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/zicons.dart';
import 'auth_screen.dart';
import 'shell.dart';
import 'verify/phone_verify_screen.dart';

/// «Забрать профиль» (045): агент открыл ссылку zumihome.com/?claim=…
/// 1) войти или зарегистрироваться, 2) подтвердить свой телефон кодом, 3) «Take my profile».
/// Номер должен совпасть с номером из приглашения — это проверяет сервер.
class ClaimProfileScreen extends StatefulWidget {
  const ClaimProfileScreen({super.key, required this.token});
  final String token;

  @override
  State<ClaimProfileScreen> createState() => _ClaimProfileScreenState();
}

class _ClaimProfileScreenState extends State<ClaimProfileScreen> {
  late Future<Map<String, dynamic>> _info = context.read<AppState>().repo.claimProfileInfo(widget.token).then((m) {
    // ссылка уже не работает — больше не открываем её при каждом запуске
    if (m['ok'] != true) context.read<AppState>().clearPendingClaim();
    return m;
  });
  bool _busy = false;
  String? _error;

  Future<void> _verifyPhone(String hint) async {
    final app = context.read<AppState>();
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
          builder: (_) => PhoneVerifyScreen(reason: 'Confirm the phone number from your invite ($hint).')),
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
      if (e.code == 'PHONE_REQUIRED') {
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
            // шаг 1: войти или зарегистрироваться (как агент)
            if (!app.signedIn) {
              return AuthScreen(
                embedded: true,
                startSignUp: true,
                initialRole: 'agent',
                reason: 'Hi $name! Your Zumi profile${agency == null ? '' : ' ($agency)'} and '
                    '${drafts == 1 ? '1 listing are' : '$drafts listings are'} ready. '
                    'Sign up or sign in, then confirm your phone $hint to take them.',
              );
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
                text: phoneOk ? 'Phone confirmed: ${app.user?.phone ?? ''}' : 'Confirm your phone $hint with a code',
                action: phoneOk ? null : ('Confirm phone', () => _verifyPhone(hint)),
              ),
              _Step(n: 3, done: false, text: 'Take the profile and your listings'),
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
