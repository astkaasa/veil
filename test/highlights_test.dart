import "package:flutter/foundation.dart";
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/catalog.dart';
import 'package:veil/highlights.dart';

void main() {
  final url = '${homes.first}view_video.php?viewkey=test';
  test(
    'peaks use time buckets, exclude startup spike and order by playback',
    () {
      final p = decodePage((
        url,
        '<script>var data={"hotspots":[20,1,9,1,1,1,18,1]};</script>',
      ));
      final m = p.highlights.moments(const Duration(seconds: 80));
      expect(m.map((item) => item.at.inSeconds), [20, 60]);
      expect(m.last.label, '热度峰值 · 第 1 名');
    },
  );
  test('skip flat or broken series, parse real chapters', () {
    final p = decodePage((
      url,
      '''<script>{"hotspots":[2,2,2]}</script>
      <script type="application/ld+json">{"hasPart":[{"@type":"Clip","name":"Intro","startOffset":5},{"@type":"Clip","name":"End","startOffset":999}]}</script>''',
    ));
    expect(p.highlights.heat, isEmpty);
    expect(
      p.highlights.moments(const Duration(seconds: 60)).single.label,
      'Intro',
    );
    expect(
      decodePage((url, '{"hotspots":[1,null,3]}')).highlights.heat,
      isEmpty,
    );
  });
  test('time supports seconds, minutes and hours', () {
    expect(readTime('1:03：04')!.inSeconds, 3784);
    expect(readTime('90:10')!.inSeconds, 5410);
    expect(readTime('67')!.inSeconds, 67);
    for (final invalid in ['', '2:60', '-5', '0:0:0:0']) {
      expect(readTime(invalid), isNull);
    }
  });
  test('action labels retain exact timestamps and replace adjacent peaks', () {
    final p = decodePage((
      url,
      r'''<script>{"actionTags":"Intro:11,Stage:30,Final:75","hotspots":[1,8,2,1,2,9,1,1]}</script>''',
    ));
    final marks = p.highlights.moments(const Duration(seconds: 80));
    expect(marks.where((m) => m.named).map((m) => m.label), [
      'Intro',
      'Stage',
      'Final',
    ]);
    expect(marks.first.at.inSeconds, 11);
    expect(marks.first.hot, true);
    expect(marks.where((m) => !m.named).length, 1);
  });
  final labeled = Platform.environment['VEIL_NAMED_SAMPLE'];
  if (labeled != null) {
    test('parse live named sample', () {
      final p = decodePage((url, File(labeled).readAsStringSync()));
      final names = p.highlights
          .moments(const Duration(seconds: 986))
          .where((m) => m.named);
      expect(names.map((e) => e.at.inSeconds), [186, 206, 410, 523, 584, 712]);
    });
  }
  final sample = Platform.environment['VEIL_PAGE_SAMPLE'];
  if (sample != null) {
    test('parse actual detail page from local file', () {
      final p = decodePage((url, File(sample).readAsStringSync()));
      final m = p.highlights.moments(const Duration(seconds: 640));
      expect(p.highlights.heat, isNotEmpty);
      expect(m, isNotEmpty);
      debugPrint(
        'samples=${p.highlights.heat.length}, timestamps=${m.map((e) => e.at.inSeconds)}',
      );
    });
  }
}
