import 'dart:math';

import 'package:flutter/material.dart';

import '../widgets/bible_popup.dart';
import 'bible_motivation_screen.dart';
import 'bible_verses.dart' hide BibleMotivationScreen;

/// Verse Quest - 10 rounds. Either fill in the missing word of a scripture,
/// or pick which verse it comes from. Learn the Word while you play.
class VerseQuestGame extends StatefulWidget {
  const VerseQuestGame({super.key});

  @override
  State<VerseQuestGame> createState() => _VerseQuestGameState();
}

class _Q {
  _Q(this.verse, this.blank, this.shown, this.options, this.correct);
  final dynamic verse;
  final bool blank; // true = fill the missing word, false = pick the reference
  final String shown; // verse text to display (with blank if needed)
  final List<String> options;
  final int correct;
}

class _VerseQuestGameState extends State<VerseQuestGame> {
  static const int rounds = 10;
  final _rnd = Random();
  final Set<int> _used = {};

  int round = 0, score = 0, streak = 0, bestStreak = 0;
  int? picked;
  late _Q q = _make();

  static final _junk = RegExp(r"[^A-Za-z']");
  static final _wordRe = RegExp(r"[A-Za-z']+");
  String _clean(String w) => w.replaceAll(_junk, '').toLowerCase();

  _Q _make() {
    if (_used.length >= kVerses.length) _used.clear();
    int idx;
    do {
      idx = _rnd.nextInt(kVerses.length);
    } while (_used.contains(idx));
    _used.add(idx);
    final v = kVerses[idx];

    if (_rnd.nextBool()) {
      final toks = v.text.split(' ');
      final cand = [
        for (var i = 0; i < toks.length; i++)
          if (_clean(toks[i]).length >= 5) i
      ];
      if (cand.isNotEmpty) {
        final at = cand[_rnd.nextInt(cand.length)];
        final ans = _clean(toks[at]);
        final pool = <String>{};
        var guard = 0;
        while (pool.length < 3 && guard++ < 500) {
          final o = kVerses[_rnd.nextInt(kVerses.length)].text.split(' ');
          final w = _clean(o[_rnd.nextInt(o.length)]);
          if (w.length >= 5 && w != ans) pool.add(w);
        }
        final opts = [ans, ...pool]..shuffle(_rnd);
        toks[at] = toks[at].replaceFirst(_wordRe, '_____');
        return _Q(v, true, toks.join(' '), opts, opts.indexOf(ans));
      }
    }
    final refs = <String>{};
    while (refs.length < 3) {
      final r = kVerses[_rnd.nextInt(kVerses.length)].ref;
      if (r != v.ref) refs.add(r);
    }
    final opts = [v.ref, ...refs]..shuffle(_rnd);
    return _Q(v, false, v.text, opts, opts.indexOf(v.ref));
  }

  void _pick(int i) {
    if (picked != null) return;
    setState(() {
      picked = i;
      if (i == q.correct) {
        score++;
        streak++;
        bestStreak = max(bestStreak, streak);
      } else {
        streak = 0;
      }
    });
  }

  void _next() {
    setState(() {
      round++;
      picked = null;
      if (round < rounds) q = _make();
    });
  }

  void _restart() {
    setState(() {
      round = 0;
      score = 0;
      streak = 0;
      bestStreak = 0;
      picked = null;
      _used.clear();
      q = _make();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Verse Quest'),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: SafeArea(
        child: round >= rounds ? _result() : _question(),
      ),
    );
  }

  Widget _question() {
    final answered = picked != null;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        LinearProgressIndicator(
          value: round / rounds,
          color: kGold,
          backgroundColor: Colors.white12,
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Round ${round + 1}/$rounds',
                style: const TextStyle(color: Colors.white70)),
            Text('Score $score   🔥 $streak',
                style: const TextStyle(
                    color: kGold, fontWeight: FontWeight.bold)),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          q.blank ? 'Fill in the missing word' : 'Which verse is this from?',
          style: const TextStyle(
              color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF111111),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: kGold.withValues(alpha: .6)),
          ),
          child: Text(
            '"${answered && q.blank ? q.verse.text : q.shown}"',
            style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                height: 1.4,
                fontStyle: FontStyle.italic),
          ),
        ),
        const SizedBox(height: 16),
        for (var i = 0; i < q.options.length; i++) _option(i),
        if (answered) ...[
          const SizedBox(height: 8),
          Text(
            picked == q.correct
                ? 'Correct! ${q.verse.ref}'
                : 'Not quite - it is ${q.verse.ref}',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: picked == q.correct ? Colors.greenAccent : Colors.redAccent,
                fontWeight: FontWeight.bold,
                fontSize: 16),
          ),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: _next,
            child: Text(round == rounds - 1 ? 'See results' : 'Next'),
          ),
        ],
      ],
    );
  }

  Widget _option(int i) {
    Color border = Colors.white38;
    Color bg = Colors.transparent;
    if (picked != null) {
      if (i == q.correct) {
        border = Colors.greenAccent;
        bg = Colors.green.withValues(alpha: .25);
      } else if (i == picked) {
        border = Colors.redAccent;
        bg = Colors.red.withValues(alpha: .25);
      }
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: OutlinedButton(
        onPressed: () => _pick(i),
        style: OutlinedButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: Colors.white,
          side: BorderSide(color: border, width: 1.5),
          minimumSize: const Size.fromHeight(52),
        ),
        child: Text(q.options[i], style: const TextStyle(fontSize: 16)),
      ),
    );
  }

  Widget _result() {
    final msg = score >= 9
        ? 'Mighty in the Word! 🏆'
        : score >= 6
            ? 'Well done, keep growing! 🌱'
            : 'Keep reading, keep believing! 📖';
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const SizedBox(height: 20),
        const Center(child: Text('✝️', style: TextStyle(fontSize: 64))),
        const SizedBox(height: 10),
        Center(
          child: Text('$score / $rounds',
              style: const TextStyle(
                  color: kGold, fontSize: 44, fontWeight: FontWeight.w900)),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text(msg,
              style: const TextStyle(color: Colors.white, fontSize: 18)),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text('Best streak: $bestStreak',
              style: const TextStyle(color: Colors.white60)),
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: _restart, child: const Text('Play again')),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const BibleMotivationScreen()),
          ),
          child: const Text('Read the verses'),
        ),
        const SizedBox(height: 20),
        const JesusInviteBanner(),
      ],
    );
  }
}