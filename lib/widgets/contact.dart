import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../models/models.dart';
import '../screens/auth_screen.dart';
import '../screens/chat_screen.dart';
import '../screens/verify/phone_verify_screen.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'common.dart';
import 'zicons.dart';

/// Связь с автором объявления.
/// Номер больше не приходит вместе с объявлением: его выдаёт сервер по кнопке,
/// только тому, кто вошёл и подтвердил свой телефон (не больше 15 номеров в сутки).
class Contact {
  /// Уже показанные номера в этом сеансе — повторно сервер не спрашиваем
  static final Map<String, String> _revealed = {};

  /// Общие проверки перед запросом номера: «только чат», есть ли номер, вход, подтверждённый телефон
  static Future<bool> _ready(
    BuildContext context, {
    required bool chatOnly,
    required bool hasPhone,
    required String? ownerId,
  }) async {
    final app = context.read<AppState>();
    if (chatOnly) {
      showSnack(context, 'This person prefers chat — send a message instead');
      return false;
    }
    if (!hasPhone) {
      showSnack(context, 'No phone number here — use chat');
      return false;
    }
    if (!app.signedIn) {
      final ok = await Navigator.push<bool>(
        context,
        MaterialPageRoute(builder: (_) => const AuthScreen(reason: 'Sign in to see the phone number.')),
      );
      if (ok != true || !context.mounted) return false;
    }
    return true;
  }

  /// Спросить номер у сервера (ошибки — понятным сообщением)
  static Future<String?> _ask(BuildContext context, String key, Future<String> Function() fetch,
      {bool retried = false}) async {
    final cached = _revealed[key];
    if (cached != null) return cached;
    try {
      final n = await fetch();
      if (n.isEmpty) return null;
      _revealed[key] = n;
      return n;
    } on AppException catch (e) {
      // 049: 3 номера в день — с почтой; больше (до 15) — с подтверждённым телефоном
      if (!retried && context.mounted && (e.code == 'PHONE_FOR_MORE' || e.code == 'PHONE_NOT_VERIFIED')) {
        final more = e.code == 'PHONE_FOR_MORE';
        final go = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(more ? 'See more numbers' : 'One quick check first'),
            content: Text(
              more
                  ? 'You have seen 3 numbers today. Confirm your phone once to see up to 15 numbers a day — '
                      'it takes a minute with WhatsApp. You can also write to the author in chat.'
                  : 'To protect agents and owners from spam, numbers are shown to people who confirmed their email '
                      '(3 a day) or phone (15 a day). Confirming your phone takes a minute with WhatsApp.',
              style: const TextStyle(height: 1.4),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Not now')),
              // 052: почта ещё не подтверждена — можно просто нажать ссылку в письме
              if (!more) TextButton(onPressed: () => Navigator.pop(ctx, 'email'), child: const Text('Email me a link')),
              TextButton(onPressed: () => Navigator.pop(ctx, 'phone'), child: const Text('Confirm phone')),
            ],
          ),
        );
        if (go == null || !context.mounted) return null;
        if (go == 'email') {
          try {
            final to = await context.read<AppState>().repo.sendEmailCheck();
            if (context.mounted) {
              showSnack(context, 'We sent a link to $to. Open it, then tap the number again.');
            }
          } on AppException catch (e2) {
            if (context.mounted) showSnack(context, e2.message);
          } catch (e2) {
            if (context.mounted) showSnack(context, '$e2');
          }
          return null;
        }
        final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const PhoneVerifyScreen()));
        if (ok != true || !context.mounted) return null;
        return _ask(context, key, fetch, retried: true);
      }
      if (context.mounted) showSnack(context, e.message);
      return null;
    } catch (e) {
      if (context.mounted) showSnack(context, '$e');
      return null;
    }
  }

  /// Номер из объявления: вход → подтверждение телефона → сервер
  static Future<String?> _number(BuildContext context, Property p) async {
    if (_revealed[p.id] != null) return _revealed[p.id];
    if (!await _ready(context, chatOnly: p.chatOnly, hasPhone: p.hasPhone, ownerId: p.ownerId)) return null;
    if (!context.mounted) return null;
    final repo = context.read<AppState>().repo;
    return _ask(context, p.id, () => repo.revealPhone(p.id));
  }

  /// WhatsApp агента со страницы агента — с теми же проверками и тем же лимитом
  static Future<void> agentWhatsapp(BuildContext context, PublicProfile pr) async {
    context.read<AppState>().repo.trackClick('app_agent_whatsapp', target: pr.id);
    final key = 'agent:${pr.id}';
    if (_revealed[key] == null) {
      if (!await _ready(context, chatOnly: pr.contactMode == 'chat', hasPhone: pr.hasWhatsapp, ownerId: pr.id)) {
        return;
      }
      if (!context.mounted) return;
    }
    final repo = context.read<AppState>().repo;
    final n = await _ask(context, key, () => repo.revealAgentWhatsapp(pr.id));
    if (n != null) await _waText(n, 'Hi! I found you on Zumi and would like to ask about your properties.');
  }

  /// «Show number»: окно с номером и кнопками Call / WhatsApp / Copy
  static Future<void> showNumber(BuildContext context, Property p) async {
    context.read<AppState>().repo.trackClick('app_show_number', target: p.id);
    final n = await _number(context, p);
    if (n == null || !context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Zc.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(p.contactName ?? 'Seller', style: const TextStyle(color: Zc.grey)),
            const SizedBox(height: 6),
            SelectableText(n, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: Zc.green)),
            const SizedBox(height: 6),
            const Text('Say you found the listing on Zumi. Never pay before viewing.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Zc.grey)),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Zc.orange, padding: const EdgeInsets.symmetric(vertical: 14)),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _dial(n);
                  },
                  icon: const Icon(ZI.phone),
                  label: const Text('Call'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Zc.green,
                    side: const BorderSide(color: Zc.green),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _wa(n, p);
                  },
                  icon: const Icon(ZI.whatsapp),
                  label: const Text('WhatsApp'),
                ),
              ),
            ]),
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: n));
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) showSnack(context, 'Number copied');
              },
              icon: const Icon(ZI.copy, size: 18, color: Zc.grey),
              label: const Text('Copy number', style: TextStyle(color: Zc.grey)),
            ),
          ]),
        ),
      ),
    );
  }

  static Future<void> call(BuildContext context, Property p) async {
    context.read<AppState>().repo.trackClick('app_call', target: p.id);
    final n = await _number(context, p);
    if (n != null) await _dial(n);
  }

  static Future<void> whatsapp(BuildContext context, Property p) async {
    context.read<AppState>().repo.trackClick('app_whatsapp', target: p.id);
    final n = await _number(context, p);
    if (n != null) await _wa(n, p);
  }

  static Future<void> _dial(String n) => launchUrl(Uri(scheme: 'tel', path: n.replaceAll(' ', '')));

  static Future<void> _wa(String n, Property p) => _waText(n, whatsappTemplate(p));

  /// Готовое сообщение для WhatsApp: какой дом, сколько стоит, где — человек может дописать своё
  static String whatsappTemplate(Property p) {
    final link = AppConfig.siteUrl == null ? null : '${AppConfig.siteUrl}/l/${p.id}';
    return [
      'Hi! I found your listing on Zumi:',
      '🏠 ${p.title}${p.specsLine.isEmpty ? '' : ' (${p.specsLine.replaceAll(',  ', ', ')})'}',
      '💰 ${p.priceLabel}',
      '📍 ${p.locationLine.isEmpty ? 'Zambia' : p.locationLine}',
      if (link != null) link,
      '',
      'Is it still available? When can I come to view it?',
    ].join('\n');
  }

  static Future<void> _waText(String n, String message) {
    final phone = n.replaceAll(RegExp(r'[^0-9]'), '');
    final text = Uri.encodeComponent(message);
    return launchUrl(Uri.parse('https://wa.me/$phone?text=$text'), mode: LaunchMode.externalApplication);
  }

  static Future<void> message(BuildContext context, Property p) async {
    final app = context.read<AppState>();
    app.repo.trackClick('app_chat', target: p.id);
    if (!app.signedIn) {
      final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const AuthScreen()));
      if (ok != true || !context.mounted) return;
    }
    try {
      final id = await app.repo.startConversation(p.id);
      app.chatsChanged();
      if (!context.mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => ChatScreen(conversationId: id, title: p.contactName ?? p.title, propertyId: p.id)),
      );
    } catch (e) {
      if (context.mounted) showSnack(context, '$e');
    }
  }
}
