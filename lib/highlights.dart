import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:html/dom.dart';

typedef Moment = ({Duration at, String label, bool hot, bool named});

String clockText(Duration d) =>
    d.toString().split('.').first.replaceFirst(RegExp(r'^0:'), '');

Duration? readTime(String text) {
  final parts = text.trim().replaceAll('：', ':').split(':');
  if (parts.length > 3 || parts.any((s) => !RegExp(r'^\d{1,5}$').hasMatch(s))) {
    return null;
  }
  final values = parts.map(int.parse);
  if (values.skip(1).any((n) => n >= 60)) return null;
  return Duration(seconds: values.fold<int>(0, (t, v) => t * 60 + v));
}

class Highlights {
  final List<double> heat;
  final List<Moment> chapters;
  const Highlights([this.heat = const [], this.chapters = const []]);

  factory Highlights.parse(Document doc, String body) {
    final values = <double>[];
    final match = RegExp(r'"hotspots"\s*:\s*\[([\d.,\s]+)\]').firstMatch(body);
    if (match != null && match[1]!.length < 250000) {
      for (final item in match[1]!.split(',')) {
        final n = double.tryParse(item.trim());
        if (n == null || !n.isFinite || n < 0) {
          values.clear();
          break;
        }
        values.add(n);
      }
    }
    final chapters = <Moment>[];
    void chapter(dynamic raw, dynamic title) {
      final seconds = double.tryParse(raw.toString());
      if (seconds == null ||
          !seconds.isFinite ||
          seconds < 0 ||
          seconds > 86400 ||
          chapters.length >= 100) {
        return;
      }
      final at = Duration(milliseconds: (seconds * 1000).round());
      if (chapters.any((c) => c.at == at)) return;
      chapters.add((
        at: at,
        label: title is String && title.trim().isNotEmpty ? title.trim() : '章节',
        hot: false,
        named: title is String && title.trim().isNotEmpty,
      ));
    }

    // The site's timeline labels and its sampled viewing curve are separate.
    final actionTags = RegExp(r'"actionTags"\s*:\s*("(?:[^"\\]|\\.)*")');
    for (final match in actionTags.allMatches(body)) {
      if (match[1]!.length > 65536) continue;
      try {
        final tags = jsonDecode(match[1]!) as String;
        for (final entry in tags.split(',')) {
          final sep = entry.lastIndexOf(':');
          if (sep <= 0) continue;
          final name = entry.substring(0, sep).trim();
          if (name.isNotEmpty) chapter(entry.substring(sep + 1).trim(), name);
        }
      } on FormatException {
        continue;
      }
    }
    for (final e in doc.querySelectorAll(
      'script[type="application/ld+json"]',
    )) {
      try {
        final data = jsonDecode(e.text);
        if (data is Map && data['hasPart'] is List) {
          for (final c in data['hasPart']) {
            if (c is Map && c['@type'] == 'Clip') {
              chapter(c['startOffset'], c['name']);
            }
          }
        }
      } on FormatException {
        continue;
      }
    }
    for (final e in doc.querySelectorAll(
      '[data-chapter][data-time],.chapters [data-start],.actionTagList [data-time]',
    )) {
      chapter(
        e.attributes['data-time'] ?? e.attributes['data-start'],
        e.attributes['data-chapter'] ?? e.attributes['title'] ?? e.text,
      );
    }
    if (values.length < 3) return Highlights(const [], chapters);
    final min = values.reduce(math.min);
    final range = values.reduce(math.max) - min;
    return Highlights(
      range == 0 ? const [] : values.map((n) => (n - min) / range).toList(),
      chapters,
    );
  }

  List<Moment> moments(Duration duration) {
    // Relative heat samples need a duration, absolute chapters do not.
    if (duration <= Duration.zero) {
      return chapters.toList()..sort((a, b) => a.at.compareTo(b.at));
    }
    final result = chapters.where((m) => m.at < duration).toList();
    final count = heat.length;
    if (count >= 3) {
      // Local maxima, ranked by prominence over the surrounding samples.
      final peaks = <int>[];
      final scores = <int, double>{};
      final radius = math.max(2, count ~/ 32);
      for (int i = 1; i < count - 1; i++) {
        if (heat[i] <= heat[i - 1] || heat[i] < heat[i + 1]) continue;
        final left = heat.sublist(math.max(0, i - radius), i).reduce(math.min);
        final right = heat
            .sublist(i + 1, math.min(count, i + radius + 1))
            .reduce(math.min);
        final rise = heat[i] - math.max(left, right);
        if (rise < 0.012) continue;
        scores[i] = rise + heat[i] * .45;
        peaks.add(i);
      }
      peaks.sort((a, b) => scores[b]!.compareTo(scores[a]!));
      final picked = <int>[];
      for (final i in peaks) {
        if (picked.any((j) => (j - i).abs() < math.max(2, count ~/ 18))) {
          continue;
        }
        picked.add(i);
        final at = Duration(milliseconds: duration.inMilliseconds * i ~/ count);
        final tolerance = math.min(5000, duration.inMilliseconds ~/ count);
        final nearby =
            chapters
                .where(
                  (c) =>
                      c.at < duration &&
                      (c.at - at).inMilliseconds.abs() <= tolerance,
                )
                .toList()
              ..sort((a, b) => (a.at - at).abs().compareTo((b.at - at).abs()));
        if (nearby.isNotEmpty) {
          final c = nearby.first;
          final index = result.indexWhere((item) => item.at == c.at);
          result[index] = (at: c.at, label: c.label, hot: true, named: c.named);
        } else {
          result.add((
            at: at,
            label: '热度峰值 · 第 ${picked.length} 名',
            hot: true,
            named: false,
          ));
        }
        if (picked.length == 8) break;
      }
    }
    return result..sort((a, b) => a.at.compareTo(b.at));
  }
}

class HeatGraph extends CustomPainter {
  const HeatGraph(this.samples, this.marks);
  final List<double> samples;
  final List<double> marks;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..moveTo(0, size.height);
    for (int i = 0; i < samples.length; i++) {
      path.lineTo(
        i * size.width / samples.length,
        size.height * (.93 - .9 * samples[i]),
      );
    }
    path.lineTo(size.width, size.height);
    path.close();
    canvas.drawPath(
      path,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xffffbb6d), Color(0x8043e0bd)],
        ).createShader(Offset.zero & size),
    );
    final dot = Paint()..color = const Color(0xffffbf70);
    for (final f in marks) {
      canvas.drawCircle(Offset(f * size.width, size.height - 2), 2, dot);
    }
  }

  @override
  bool shouldRepaint(HeatGraph old) =>
      old.samples != samples || old.marks != marks;
}
