import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'common.dart';
import 'results.dart';

/// Главная: «What are you looking for?» (один вопрос) и подборка «For you».
/// Всё выключается: на сервере (app_settings 'personalize') или самим человеком в профиле.
class ForYouBlock extends StatelessWidget {
  const ForYouBlock({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (app.askGoal) const _GoalCard(),
      _ForYouList(key: ValueKey('fy${app.interestsVersion}-${app.recentlyViewed.length}-${app.favorites.length}')),
    ]);
  }
}

class _GoalCard extends StatelessWidget {
  const _GoalCard();

  static const _goals = <(String, Map<String, dynamic>?)>[
    ('Rent a home', {'deal': 'rent'}),
    ('Buy a home', {'deal': 'sale', 'type': 'house'}),
    ('Land to build', {'deal': 'sale', 'type': 'land'}),
    ('Business space', {'type': 'commercial'}),
  ];

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 18),
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(
            child: Text('What are you looking for?',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: Zc.green)),
          ),
          IconButton(
            tooltip: 'Not now',
            onPressed: () => app.setGoal(null),
            icon: const Icon(Icons.close, size: 20, color: Zc.grey),
          ),
        ]),
        const Text('We\'ll show you the right homes first.', style: TextStyle(fontSize: 14, color: Zc.grey)),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final g in _goals)
            ActionChip(
              label: Text(g.$1),
              onPressed: () => app.setGoal(g.$2),
              backgroundColor: Zc.chip,
              side: BorderSide.none,
              shape: const StadiumBorder(),
              labelStyle: const TextStyle(color: Zc.green, fontSize: 15),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            ),
        ]),
      ]),
    );
  }
}

class _ForYouList extends StatefulWidget {
  const _ForYouList({super.key});

  @override
  State<_ForYouList> createState() => _ForYouListState();
}

class _ForYouListState extends State<_ForYouList> {
  late final Future<List<Recommended>> _future = context.read<AppState>().repo.recommendForMe(limit: 12);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Recommended>>(
      future: _future,
      builder: (context, snap) {
        final list = snap.data ?? const <Recommended>[];
        // мало подходящего — блок не показываем (пустых подборок не бывает)
        if (list.length < 3) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionHeader('For you'),
          SizedBox(
            height: 283,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              itemCount: list.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => SizedBox(
                width: 170,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  PropertySmallCard(p: list[i].property, onTap: () => openProperty(context, list[i].property)),
                  const SizedBox(height: 4),
                  Text(list[i].reason,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: Color(0xFFB8492B), height: 1.25)),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 22),
        ]);
      },
    );
  }
}
