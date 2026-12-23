import 'package:flutter/material.dart';

import 'fruit_crush.dart';
import 'fruit_cutter.dart';
import 'lone_warrior.dart';
import 'ludo_game.dart';
import 'whot_game.dart';

class _Entry {
  const _Entry(this.emoji, this.title, this.build);
  final String emoji;
  final String title;
  final Widget Function() build;
}

final List<_Entry> _entries = [
  _Entry('🎲', 'Ludo (2P)', () => const LudoGame()),
  _Entry('🃏', 'Whot (2P)', () => const WhotGame()),
  _Entry('🍉', 'Fruit Cutter', () => const FruitCutterGame()),
  _Entry('🍬', 'Fruit Crush', () => const FruitCrushGame()),
  _Entry('🔫', 'Lone Warrior', () => const LoneWarriorGame()),
];

/// Horizontal strip of the new games, shown above your existing GamesTab.
class NewGamesStrip extends StatelessWidget {
  const NewGamesStrip({super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 96,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.all(10),
        itemCount: _entries.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          final e = _entries[i];
          return InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => e.build())),
            child: Container(
              width: 96,
              decoration: BoxDecoration(
                color: Colors.deepPurple.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.deepPurple, width: 1.2),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(e.emoji, style: const TextStyle(fontSize: 30)),
                  const SizedBox(height: 4),
                  Text(e.title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}