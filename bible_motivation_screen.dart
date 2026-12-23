import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/bible_popup.dart';
import 'bible_verses.dart';

/// Maximum number of scriptures shown in the Daily Word screen.
const int kMaxVerses = 50;

/// Swipe through up to 50 motivational scriptures.
class BibleMotivationScreen extends StatefulWidget {
  const BibleMotivationScreen({super.key});

  @override
  State<BibleMotivationScreen> createState() => _BibleMotivationScreenState();
}

class _BibleMotivationScreenState extends State<BibleMotivationScreen> {
  // First 50 verses only (or fewer, if kVerses has less than 50).
  static final _verses = kVerses.take(kMaxVerses).toList();

  final _rnd = Random();
  late final int _start = _rnd.nextInt(_verses.length);
  late final PageController _pc = PageController(initialPage: _start);
  late int _i = _start;

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  void _go(int i) => _pc.animateToPage(
        i.clamp(0, _verses.length - 1).toInt(),
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );

  void _copy() {
    final v = _verses[_i];
    Clipboard.setData(ClipboardData(text: '"${v.text}" - ${v.ref} (KJV)'));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Verse copied')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Daily Word'),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _pc,
                itemCount: _verses.length,
                onPageChanged: (i) => setState(() => _i = i),
                itemBuilder: (_, i) {
                  final v = _verses[i];
                  return Padding(
                    padding: const EdgeInsets.all(20),
                    child: Container(
                      padding: const EdgeInsets.all(22),
                      decoration: BoxDecoration(
                        color: const Color(0xFF111111),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: kGold, width: 1.5),
                      ),
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('📖', style: TextStyle(fontSize: 44)),
                              const SizedBox(height: 16),
                              Text('"${v.text}"',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 21,
                                      height: 1.45,
                                      fontStyle: FontStyle.italic)),
                              const SizedBox(height: 16),
                              Text('- ${v.ref} (KJV)',
                                  style: const TextStyle(
                                      color: kGold,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold)),
                              const SizedBox(height: 10),
                              Text('${i + 1} / ${_verses.length}',
                                  style: const TextStyle(
                                      color: Colors.white38, fontSize: 12)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    onPressed: _i > 0 ? () => _go(_i - 1) : null,
                    icon: const Icon(Icons.chevron_left),
                    color: Colors.white,
                    iconSize: 34,
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _go(_rnd.nextInt(_verses.length)),
                    icon: const Icon(Icons.shuffle),
                    label: const Text('Random'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _copy,
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy'),
                  ),
                  IconButton(
                    onPressed:
                        _i < _verses.length - 1 ? () => _go(_i + 1) : null,
                    icon: const Icon(Icons.chevron_right),
                    color: Colors.white,
                    iconSize: 34,
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: JesusInviteBanner(),
            ),
          ],
        ),
      ),
    );
  }
}