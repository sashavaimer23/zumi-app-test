import 'package:flutter/material.dart';

import '../theme.dart';
import 'zicons.dart';

/// Короткий инструктаж «Как пользоваться Zumi» — про профиль агента: где что лежит и что делать.
/// Показывается один раз после «забрать профиль» и по кнопке «How Zumi works» на плашке.
Future<void> showProfileGuide(BuildContext context, {int prepared = 0, VoidCallback? onShowListings}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Zc.bg,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) => _Guide(prepared: prepared, onShowListings: onShowListings),
  );
}

class _Guide extends StatelessWidget {
  const _Guide({required this.prepared, this.onShowListings});
  final int prepared;
  final VoidCallback? onShowListings;

  @override
  Widget build(BuildContext context) {
    final steps = <(IconData, String, String)>[
      if (prepared > 0)
        (
          ZI.houseCheck,
          'Publish your listings',
          'Scroll down on this page to "Your listings are ready". Open each one, check the photos and the price, '
              'then tap Publish. Nobody sees them before you do.'
        ),
      (
        ZI.plusCircle,
        'Add a new listing',
        'Tap "Post a listing" (or + in the menu). Photos, price, area — about 3 minutes. '
            'The first photo is the cover, so choose a bright one.'
      ),
      (
        ZI.storefront,
        'Share your catalogue',
        'All your listings are on one page with your own link. Send it to clients in WhatsApp '
            'or print the QR code on business cards.'
      ),
      (
        ZI.chat,
        'Answer clients',
        'Messages from clients arrive in Chats. A quick answer brings more calls.'
      ),
      (
        ZI.clock,
        'Keep listings fresh',
        'Rented or sold? Open My listings → ⋯ → "Mark as rented". Once a week we ask '
            '"still available?" — one tap.'
      ),
      (
        ZI.badge,
        'Get your badges',
        'Add your ZIEA licence number for the "Licensed agent" badge. Clients trust checked agents more.'
      ),
    ];
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 20),
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: Zc.lightGrey, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 16),
            Text('How Zumi works', style: zHeadline(context, size: 28)),
            const SizedBox(height: 6),
            const Text('Everything you need is here, in Profile.',
                style: TextStyle(fontSize: 14.5, color: Zc.grey)),
            const SizedBox(height: 18),
            for (var i = 0; i < steps.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: i == 0 && prepared > 0 ? Zc.orangeSoft : Zc.greenTint,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(steps[i].$1, size: 20, color: i == 0 && prepared > 0 ? Zc.orange : Zc.green),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${i + 1}. ${steps[i].$2}',
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: Zc.green)),
                      const SizedBox(height: 3),
                      Text(steps[i].$3, style: const TextStyle(fontSize: 13.5, height: 1.4, color: Zc.text)),
                    ]),
                  ),
                ]),
              ),
            const SizedBox(height: 6),
            if (prepared > 0 && onShowListings != null)
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Zc.orange,
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: () {
                  Navigator.pop(context);
                  onShowListings!();
                },
                child: Text(prepared == 1 ? 'Show my listing' : 'Show my $prepared listings',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Got it', style: TextStyle(color: Zc.green, fontSize: 15)),
            ),
          ],
        ),
      ),
    );
  }
}
